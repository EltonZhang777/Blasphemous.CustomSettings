# Blasphemous.CustomSettings
A Blasphemous 1 mod that allows other mods to customize settings tabs.

This is the maintenance guide for the migrated project baseline. The baseline migration decisions are recorded in [ADR 0002](docs/adr/0002-template-baseline-migration-boundaries.md). The mod is still the nested `net35` project under `Blasphemous.CustomSettings/`; its identity, dependencies, and gameplay code were not replaced by the migration. The CI and release workflows now follow the directly referenced sibling PR 135 implementation described below; where earlier CI mechanisms in ADR 0002 differ, the current README records what replaces them.

## Prerequisites and supported tooling

- **Windows** is the supported build, test, formatting, and packaging environment. The hosted validation workflows use GitHub's `windows-latest` runner and PowerShell.
- The **.NET 10 SDK** is the build orchestrator. The hosted workflows select the floating `10.0.x` SDK through `actions/setup-dotnet@v6`. Local observations recorded for this baseline used .NET SDK `10.0.401`, runtime `10.0.16`, PowerShell `7.6.11`, and Git `2.53.0.windows.1`. An exact patch version is not pinned for CI; different SDK patches can change tool normalization.
- The production project targets `net35` and uses the restored Blasphemous package dependencies. The adjacent test project targets `net48` and gets its framework reference assemblies from `Microsoft.NETFramework.ReferenceAssemblies.net48`. The tests run in the .NET Framework xUnit host on Windows; no game installation or mod initialization is required to compile, test, format, or package.
- NuGet restore needs access to feeds containing the declared package versions, or a populated package cache. Use PowerShell 7.2 or later to run `scripts/check-crlf.ps1` and the local CI contract tests, which declare `#requires -Version 7.2`; the Windows hosted jobs use `pwsh`. Only the release path needs the GitHub CLI (`gh`) and a token with the permissions described below; the Discord notification uses `jq` and `curl` on its Linux runner.

All generated outputs (`bin/`, `obj/`, `publish/`, and release output directories) are build products and must not be committed. For a clean verification, use a disposable checkout or isolated copy rather than overwriting artifacts you already have in a working checkout.

## Build, test, and package

Run these commands from the repository root in PowerShell. They are the same commands used by the `build-and-test` validation job:

```powershell
dotnet restore .\Blasphemous.CustomSettings.sln
dotnet build .\Blasphemous.CustomSettings.sln --configuration Release --no-restore -p:DeployToGame=false
dotnet test .\Blasphemous.CustomSettings.sln --configuration Release --no-build
```

The solution retains the original production project and its project ID, and adds the adjacent `Blasphemous.CustomSettings.Tests` project. The production project directly references `Blasphemous.NewbieEltonLibs` `0.2.1` (along with the existing `Blasphemous.GameLibs` `4.0.67` and `Blasphemous.ModdingAPI` `3.0.1` references). The test project directly references the real nested production project; it does not copy, link, stub, or recompile production source.

### The blank test entry

`Blasphemous.CustomSettings.Tests` is intentionally empty: it adds no test source, behavior assertions, fake feature, or coverage claim. Its purpose is a genuine compile, project-reference, and xUnit host path for future product tests approved on their own terms. It is marked `IsTestProject` and `IsPackable=false`.

A successful run can therefore discover and execute **zero tests**, and the test host can still exit successfully. Treat that as proof that the entry compiles and starts, not as evidence of mod behavior or coverage. Test outputs and test dependencies are not part of either distributed package.

### Runtime payload and archive

Both an ordinary solution build and a default build of `Blasphemous.CustomSettings/Blasphemous.CustomSettings.csproj` trigger reusable MSBuild packaging from the project's `.targets` file. The runtime package is anchored at the solution root, so the two build entry points produce the same layout:

| Product | Relative path | Contents |
| --- | --- | --- |
| Expanded runtime package | `publish/CustomSettings/` | Exactly `plugins/CustomSettings.dll` and `data/Blasphemous.NewbieEltonLibs.dll` |
| Runtime ZIP | `publish/CustomSettings.zip` | The same two files under those relative paths |

`plugins/CustomSettings.dll` is the freshly built target assembly, staged from that build's `TargetPath` (normally `Blasphemous.CustomSettings/bin/Release/CustomSettings.dll`). `data/Blasphemous.NewbieEltonLibs.dll` is copied from the restored declared NuGet dependency `Blasphemous.NewbieEltonLibs` version `0.2.1`, under that package's `lib/net35/` folder. It is neither recompiled nor taken from a checked-in mystery binary. There are currently no tracked runtime resources, so no third payload file is invented. Other compile-time package references are not bundled as runtime data.

Packaging validates that the fresh plugin and restored data DLL exist, removes the prior expanded runtime directory and archive, recreates the two-file layout, and creates the archive. Consequently, stale files already sitting in those runtime output locations do not enter the rebuilt archive. To inspect the result, read both files from the fresh expanded output or ZIP and compare their bytes with the fresh build output and restored dependency.

The runtime archive excludes debug symbols, XML documentation side files, test assemblies, xUnit and test SDK components, test project references or outputs, restore artifacts, and unrelated build output. Those exclusions are deliberate: they are not runtime payload.

### Ordinary NuGet pack-on-build

`GeneratePackageOnBuild` remains enabled in the production project. An ordinary Release build packs automatically at the checked-in version `0.1.0`; no manual `dotnet pack` is required. The default output is:

`Blasphemous.CustomSettings/bin/Release/Blasphemous.CustomSettings.0.1.0.nupkg`

The package identity remains `Blasphemous.CustomSettings`. Its contract includes `lib/net35/CustomSettings.dll`, the generated `lib/net35/CustomSettings.xml`, and dependency metadata for `Blasphemous.GameLibs` `4.0.67`, `Blasphemous.ModdingAPI` `3.0.1`, and `Blasphemous.NewbieEltonLibs` `0.2.1` under the `.NETFramework3.5` group. It contains no test project assembly, test SDK, test runner, symbols, or unrelated outputs. The generated documentation remains in the NuGet package because it documents the package's API for mod developers and is part of its established package contract. The Mod loader consumes a runtime plugin and its declared runtime data, not API XML documentation, so that same XML file is intentionally omitted from the runtime ZIP. Removing it from the runtime archive is not permission to remove it from NuGet.

The ordinary package is a local build artifact. Tag-driven release packaging is separately explicit and is not attached to GitHub Releases as a NuGet asset.

Other useful inspection locations after a Release build include `Blasphemous.CustomSettings/bin/Release/CustomSettings.xml` (the generated documentation packed into NuGet), `Blasphemous.CustomSettings/obj/Release/ModInfo.cs` (generated version constants), and `Blasphemous.CustomSettings.Tests/bin/Release/net48/` (test host output only, never shipped).

## Deployment is explicit opt-in

Packaging never implies deployment. The `DeployToGame` target is conditioned strictly on `DeployToGame=true`; `DevFolder` names the existing directory that acts as the destination root, under which `plugins/` and `data/` live.

| `DeployToGame` | `DevFolder` / destination | Result |
| --- | --- | --- |
| Unset | Anything, including a missing, malformed, or deliberately invalid value | Packaging runs; the deployment target is skipped completely. `DevFolder` is not evaluated, inspected, read, validated, or written. The build succeeds unless another step fails. |
| `false` | Anything, including a missing, malformed, or deliberately invalid value | Identical to unset. Supplying `-p:DevFolder=...` while deployment is false does not make it a deployment request or cause any access to that path. |
| `true` | Missing or whitespace-only | The build fails overall. No deployment path is created or written, but packaging may already have completed and produced the ordinary outputs. |
| `true` | A path that does not exist or exists as a regular file, not a directory | The build fails overall before creating or writing any deployment path. Packaging may already have completed. |
| `true` | A nonblank path to an existing directory | After packaging, deploys additively as described below. |
| `true` | Existing directory, but a real destination write fails | The overall build fails even when packaging and an earlier copy succeeded. |

An explicit local deployment request looks like this (replace the destination with an existing disposable directory when testing):

```powershell
dotnet build .\Blasphemous.CustomSettings\Blasphemous.CustomSettings.csproj --configuration Release -p:DeployToGame=true -p:DevFolder=C:\path\to\existing\disposable\target
```

With a valid directory, deployment creates `plugins/` and `data/` beneath `DevFolder` as needed, then copies the staged `plugins/CustomSettings.dll` and `data/Blasphemous.NewbieEltonLibs.dll` to the same relative paths under `DevFolder`. Matching destination files are overwritten with the current bytes. Copying is additive: unrelated files, other assets, and stale package-like files already in the destination are left in place and are never cleaned up. There is no exact-mirror mode, ownership manifest, cleanup, transactional rollback, or atomic two-file deployment promise. If the second write fails, the first may already have been replaced, and the overall build still fails. Packaging outputs under the repository's `publish/` directory are not rolled back when deployment fails. No game or Steam path is hard-coded in build, packaging, or deployment logic.

## Formatting and source integrity

The repository keeps its existing `.editorconfig` and `.gitattributes`. `.editorconfig` was not changed by this migration round: its canonical Git blob equals the referenced sibling `dev` file (`d546ce49aee61de85ca92c19b73eadf7814b8c7b`), including the existing indentation, style, naming, `end_of_line = crlf`, and `insert_final_newline = true` preferences. `.gitattributes` keeps `* text=auto` for other text and assigns `*.cs text eol=crlf`, so tracked C# is checked out with CRLF.

Both hosted formatting gates follow the referenced PR 135 structure and order. The `Build` workflow checks formatting in its single `validate` job after build and test; the `formatting` job of `Validate PR` checks it independently of `build-and-test`. In both workflows the sequence is Resolve Projects, Check CRLF, Restore, Format Whitespace, and Format Style. `Resolve Projects` writes `SOLUTION`, and the read-only formatter invocations are exactly:

```powershell
dotnet restore $env:SOLUTION
dotnet format $env:SOLUTION whitespace --verify-no-changes
dotnet format $env:SOLUTION style --severity warn --verify-no-changes
```

At the repository root, the root solution path is `.\Blasphemous.CustomSettings.sln`; substitute it for `$env:SOLUTION` when running locally. The adopted commands do not pass `--no-restore` to `dotnet format`; each runs after the explicit restore. Both formatter steps use `--verify-no-changes`, and style verification uses `--severity warn`. A nonzero result fails its step. The steps never commit, push, comment on a pull request, upload corrected files, or invoke the legacy batch helper. A successful local check does not prove that a hosted run has executed on a particular revision.

The `Check CRLF` step runs `./scripts/check-crlf.ps1`, an adapted copy of this repository's former inline raw-byte gate. It reads every tracked `.cs` path from `git ls-files -z` and inspects the working-tree bytes. Every non-empty tracked C# file must contain no bare LF, no bare CR, and must end in CRLF. Violations are emitted with `::error::<path>: <reasons>` and a final failure count, and the script exits nonzero. The tracked zero-byte `Blasphemous.CustomSettings/ModEntry.cs` is an explicit, case-sensitive named exemption and is reported as an exemption, not as a checked file. Any other zero-byte tracked C# file is reported as skipped and is not counted as checked; it receives no named exemption. Keep `ModEntry.cs` empty. This script is the repository-specific part of the adopted reference workflow, which delegates its newline check to a sibling script; the zero-byte exemption preserves the existing generic-schema requirement.

The tracked `dotnet_format.bat` is an unchanged legacy **mutating** helper. It runs `dotnet restore`, then formats whitespace and style (at `--severity info`, excluding `Blasphemous.CustomSettings\obj`) without `--verify-no-changes`, and rewrites files in place. It is not part of the canonical gates above, and none of the hosted workflows calls it. Do not use it as a read-only probe or as a substitute for the CI checks.

## Hosted builds and pull-request validation

The adopted workflow file names, workflow display names, and job structure match the referenced sibling PR 135:

| Workflow file | `name` | Trigger | Jobs |
| --- | --- | --- | --- |
| `.github/workflows/build.yml` | `Build` | `push` to `main` | `validate` |
| `.github/workflows/validate-pr.yml` | `Validate PR` | `pull_request` types `opened`, `synchronize`, `reopened` | `build-and-test`, `formatting` |
| `.github/workflows/discord.yml` | `Discord` | `release` type `published` | `discord`, guarded to stable non-draft publications |
| `.github/workflows/release.yml` | `Release` | `push` tags matching `v[0-9]*` or `[0-9]*` | `release` |

The old `validation.yml` and `release-notification.yml` files were removed. The three build/release workflows use `windows-latest`, default shell `pwsh`, `actions/checkout@v7`, and `actions/setup-dotnet@v6` selecting `10.0.x`; their top-level permission is `contents: read`. The project discovery adapted from the sibling checks that there is exactly one root `*.sln` and exactly one `*.csproj` under `Blasphemous.CustomSettings` (the sibling's project directory string was replaced with this repository's). It writes `SOLUTION` to `GITHUB_ENV`; `Release` also writes `MOD_PROJECT`. There is no branch, path, or changed-file filter on the PR workflow, so draft pull requests are included and only the three listed PR activity types trigger it.

- **`Build` (`validate`):** runs sequentially: Checkout Repository, Setup .NET, Resolve Projects, Check CRLF, Restore, Build, Test, Format Whitespace, Format Style. Build and test use `dotnet restore $env:SOLUTION`, `dotnet build $env:SOLUTION -c Release --no-restore -p:DeployToGame=false`, and `dotnet test $env:SOLUTION -c Release --no-build`.
- **`Validate PR` (`build-and-test`):** runs Checkout Repository, Setup .NET, Resolve Projects, Restore, Build, Test with the same restore, build, and test commands. It has no formatting step.
- **`Validate PR` (`formatting`):** runs Checkout Repository, Setup .NET, Resolve Projects, Check CRLF, Restore, Format Whitespace, Format Style. It has no build or test step.

The two PR jobs declare no `needs:` relationship and report separately. All of these jobs have only `contents: read`, receive no repository secrets or OIDC authority, do not opt into deployment (`-p:DeployToGame=false`), and do not upload or download artifacts. The test project is still intentionally test-source-free as described above: a successful `dotnet test` can discover zero tests and only establishes that the test project compiled and the host exited successfully. None of the ordinary validation jobs invokes a release helper, GitHub CLI, NuGet login, or Discord notification.

## Tag-driven release and optional NuGet publication

`.github/workflows/release.yml` (`Release`) is a single `release` job on `windows-latest`, triggered by pushed tags matching either `v[0-9]*` or `[0-9]*`. The workflow-level permission is `contents: read`; the job has `contents: write` and `id-token: write`, because the same job prepares the GitHub draft and may publish to NuGet. The workflow exposes `NUGET_USERNAME: ${{ secrets.NUGET_USERNAME }}`. All steps below run in that job in this order; there is no separate read-only draft job, artifact handoff, or second job.

1. **Checkout Repository** uses `actions/checkout@v7` with `fetch-depth: 0`.
2. **Setup .NET** uses `actions/setup-dotnet@v6` with `dotnet-version: 10.0.x`.
3. **Validate Tag** runs inline PowerShell from the reference. It matches `GITHUB_REF_NAME` in full against the SemVer 2.0.0 pattern with an optional leading `v`. Because PowerShell `-match`/`-notmatch` and `-replace` are case-insensitive here, the pattern also admits an uppercase leading `V`; a doubled prefix, missing component, malformed identifier, extra text, or leading zero where forbidden fails the step. It removes the single leading `v`/`V` into `VERSION`, records `PRERELEASE` as `true` only when the regex prerelease group matched, and appends both to `GITHUB_ENV`. Other tag-derived text is retained. There is no additional version-normalization helper or package-content verifier.
4. **Verify Main Ancestor** runs `git fetch --no-tags origin main` and requires that fetch to exit zero, then runs `git merge-base --is-ancestor $env:GITHUB_SHA origin/main` and throws if the pushed commit is not equal to or an ancestor of the fetched `origin/main`. This is the reference's single-check method before build; it does not re-check ancestry before publication and does not separately compute tag and `HEAD` identity.
5. **Resolve Projects** performs the same single-root-solution and single-Mod-project discovery and writes `SOLUTION` and `MOD_PROJECT` to `GITHUB_ENV`.
6. **Restore** runs `dotnet restore $env:SOLUTION`.
7. **Build** runs `dotnet build $env:SOLUTION -c Release --no-restore -p:Version=$env:VERSION -p:GeneratePackageOnBuild=false -p:DeployToGame=false`.
8. **Test** runs `dotnet test $env:SOLUTION -c Release --no-build`.
9. **Pack** runs `dotnet pack $env:MOD_PROJECT -c Release --no-build --output publish/nuget -p:PackageVersion=$env:VERSION`. Packaging-on-build is disabled for the build and the explicit pack uses the derived version as `PackageVersion`. The reference commands do not set `IncludeSourceRevisionInInformationalVersion=false`, and there is no custom inspection of assembly, `ModInfo`, nuspec, archive bytes, or SHA-256 digests.
10. **Read Mod Identity** parses `MOD_PROJECT` as XML, takes the first truthy `PropertyGroup/Title` as `MOD_TITLE` and first truthy `PropertyGroup/TargetName` as `MOD_TARGET_NAME`, fails if either selected value is null or whitespace, and writes both to `GITHUB_ENV`. For the checked-in project these are `Custom Settings` and `CustomSettings`.
11. **Require Release Artifacts** requires `publish/<MOD_TARGET_NAME>.zip` to exist and exactly one `*.nupkg` under `publish/nuget`, then writes their absolute paths as `ZIP_PATH` and `NUPKG_PATH`. It checks presence and count only. The runtime ZIP is the existing MSBuild-packaged `publish/CustomSettings.zip`; the explicit package is in `publish/nuget/`.
12. **Create Or Update Draft Release** uses step-scoped `GH_TOKEN: ${{ github.token }}` and the runner's `gh`. It computes title `$env:MOD_TITLE $env:VERSION` (for example, `Custom Settings 1.2.3`) and notes `Draft release for tag.`. It calls `gh release view $env:GITHUB_REF_NAME --json isDraft --jq '.isDraft'` with stderr suppressed. If that exits zero and the result trimmed equals `true`, it runs `gh release edit` on the tag with `--draft`, `--title`, and `--notes`; if the view exits nonzero it runs `gh release create` on the tag with those same arguments. If the view succeeded but `isDraft` is not `true`, it throws before editing or uploading. Any `gh` command failure fails the step. When `PRERELEASE` is `true`, it appends `--prerelease` to the create or edit arguments; stable tags do not pass that flag. After successful create/edit it runs `gh release upload $env:GITHUB_REF_NAME $env:ZIP_PATH --clobber`.
13. **Warn Missing NuGet Username** runs only when `env.NUGET_USERNAME == ''`, emitting `Write-Warning 'NUGET_USERNAME is not set; skipping NuGet login and push.'`.
14. **NuGet Login** runs only when `env.NUGET_USERNAME != ''`, has `id: nuget-login`, uses `NuGet/login@v1`, and passes `user: ${{ env.NUGET_USERNAME }}`.
15. **Push NuGet Package** runs only when `env.NUGET_USERNAME != ''`, exposes `NUGET_API_KEY: ${{ steps.nuget-login.outputs.NUGET_API_KEY }}` only to this step, and runs `dotnet nuget push $env:NUPKG_PATH --api-key $env:NUGET_API_KEY --source https://api.nuget.org/v3/index.json --skip-duplicate`.

The draft step uploads only the runtime ZIP; the NuGet package is never attached to the GitHub release. A fresh tag creates a draft, sets its prerelease flag solely from the tag, and attaches the ZIP. An existing draft is edited in place: the workflow sets its title and notes to the values above, keeps or sets draft state, passes `--prerelease` for prerelease tags, and replaces the same-named ZIP with `--clobber`. Existing published releases are refused when the view explicitly reports a non-draft; the workflow never publishes a GitHub release and never deletes one. A nonzero `gh release view` is treated as "not found" rather than being parsed more strictly, so an authentication or transport failure reaches the create attempt and fails there if it cannot proceed. There is no asset inventory check beyond what `gh` enforces, no hash or release-field readback, and no preservation guarantee for manually edited titles, notes, or prerelease state on an existing draft. If draft or ZIP upload fails, NuGet steps do not run; if NuGet later fails, the already-created or edited GitHub draft is retained. There is no rollback, repair, retry, or cleanup automation, so review any retained draft manually before publishing it.

NuGet publication is optional and uses OIDC trusted publishing. Configure the repository Actions secret `NUGET_USERNAME` with the account expected by `NuGet/login@v1`; the official action supplies the short-lived API key through `steps.nuget-login.outputs.NUGET_API_KEY`, and no long-lived NuGet key is stored or passed on the command line. An absent or exactly empty setting takes the warning-and-skip path; whitespace is not treated as empty. The push target is the literal `https://api.nuget.org/v3/index.json`, uses the official `--skip-duplicate` option, and lets `dotnet nuget push` exit status alone decide success or failure. There is no bespoke output parser, occupied-version warning, content verification, or proof that a duplicate was skipped rather than uploaded. Stable and prerelease tags use the same push command, and a successful push can make a package public while its GitHub release remains a manual draft. Local static tests do not authorize or exercise live NuGet publication.

## Optional Discord notification for published releases

`.github/workflows/discord.yml` (`name: Discord`) is triggered only by the GitHub `release` event type `published`, with workflow permission `contents: read`. Its single `discord` job runs on `ubuntu-latest` and is guarded by `if: ${{ !github.event.release.draft && !github.event.release.prerelease }}`, so it skips draft publications and prerelease publications. Eligible publications are non-draft, non-prerelease releases of any version, including `0.x` and older major versions. The workflow neither creates, publishes, nor edits a release.

The job exposes `WEBHOOK_URL: ${{ secrets.WEBHOOK_URL }}`, `RELEASE_NAME: ${{ github.event.release.name }}`, and `RELEASE_URL: ${{ github.event.release.html_url }}` to its steps. It does not check out the repository, build, create artifacts, request OIDC, or use a third-party/marketplace action. Directly mirroring PR 135, it uses the runner's shell, `jq`, and `curl` commands:

- **Warn Missing Webhook** runs when `env.WEBHOOK_URL == ''` and echoes `::warning::WEBHOOK_URL is not set; skipping the Discord notification.` No request is sent. As with NuGet, only an absent/exactly empty value takes this skip; whitespace is not trimmed.
- **Notify Discord** runs when `env.WEBHOOK_URL != ''`. It constructs `payload=$(jq -n --arg content "Release published: $RELEASE_NAME - $RELEASE_URL" '{content: $content}')` and then runs `curl --silent --show-error --fail-with-body -H "Content-Type: application/json" -d "$payload" "$WEBHOOK_URL"`. The release name and URL are not separately validated beyond the event payload, and the webhook URL is passed on the `curl` command line (GitHub Actions masks a configured secret, but the workflow adds no custom redaction layer). A curl transport or HTTP failure fails the step; no custom payload, status handling, or retry logic is added. Configure the destination as the Actions secret `WEBHOOK_URL`. Local tests do not send to a real Discord webhook, so actual hosted delivery remains unverified until separately observed.

## Relationship to the earlier baseline CI design

The latest direct requirement is to follow the linked sibling PR 135 implementation closely, including its workflow file names, workflow display names, job/step/action names, and direct `gh`/NuGet/Discord methods. That requirement supersedes the earlier bespoke CI design recorded in ADR 0002 and previous revisions of this README. In particular, the former custom release helper scripts (`Invoke-NativeProcess`, `ReleaseAncestry`, `ReleaseArtifacts`, `ReleaseNuGet`, `ReleaseVersion`, and `Sync-DraftRelease`) and their four old test suites were removed rather than kept beside the adopted workflow. Their strict tag normalization, second ancestry check, split read-only draft job, artifact digest verification, detailed `gh` response parsing, warning for occupied NuGet versions, and custom sanitized Discord transport are no longer CI behavior. The adopted behavior is the single release job and thin `jq`/`curl` notification described above. The raw tracked-C# newline gate is retained locally as `scripts/check-crlf.ps1` because it preserves this repository's zero-byte `ModEntry.cs` exemption. ADR 0002 remains the accepted historical baseline record and is not rewritten here; this README is authoritative for the current workflows.

The remaining CI contract tests live in `.github/release-tools/tests/Invoke-AdoptedCiTests.ps1`. They check the adopted workflow inventory and steps, execute the extracted Validate Tag and Read Mod Identity PowerShell against real inputs, and run `scripts/check-crlf.ps1` in temporary Git fixtures. These are local static/fixture checks; they do not contact GitHub, NuGet, or Discord and do not prove a hosted run.

## Documentation heritage and untouched inputs

[ADR 0002](docs/adr/0002-template-baseline-migration-boundaries.md) is the accepted record of these migration boundaries and is preserved as accepted; [ADR 0001](docs/adr/0001-custom-settings-localization-boundary.md) remains the untouched localization decision and is not reopened. `CONTEXT.md` retains its Chinese domain vocabulary and operating terminology, the root agent and tracker instructions remain in force, and no new glossary term was invented for this migration. New and materially rewritten project prose is English, while intentionally preserved Chinese material remains Chinese.

[docs/spec/menu-api-spec.md](docs/spec/menu-api-spec.md) is a legacy Chinese API specification with some embedded English technical terms. Its original body, terminology, and layout are preserved unchanged. It now begins with a clearly marked additive English historical status banner. That mixture is intentional: the document records an earlier unimplemented design superseded by the current implementation and is **not the current API contract**, and the file is not a fully English translation.
