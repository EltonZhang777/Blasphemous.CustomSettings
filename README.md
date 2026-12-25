# Blasphemous.CustomSettings
A Blasphemous 1 mod that allows other mods to customize settings tabs.

This is the maintenance guide for the migrated project baseline. The baseline decisions are recorded in [ADR 0002](docs/adr/0002-template-baseline-migration-boundaries.md). The mod is still the nested `net35` project under `Blasphemous.CustomSettings/`; its identity, dependencies, and gameplay code were not replaced by the migration. The four workflows follow [CustomBackgrounds PR #15](https://github.com/EltonZhang777/Blasphemous.CustomBackgrounds/pull/15)'s workflow files, workflow steps, triggers, actions, and command vocabulary. CustomSettings-specific behavior stays directly in those workflow files, with no separate PowerShell helper or checked-in script invoked by CI. The inline adaptations retain the accepted safety boundaries for tag grammar, draft preservation, occupied NuGet versions, independent validation jobs, and blank notification settings.

## Prerequisites and supported tooling

- **Windows** is the supported build, test, formatting, and packaging environment. The hosted validation workflows use GitHub's `windows-latest` runner and PowerShell.
- The **.NET 10 SDK** is the build orchestrator. The hosted workflows select the floating `10.0.x` SDK through `actions/setup-dotnet@v6`. Local observations recorded for this baseline used .NET SDK `10.0.401`, runtime `10.0.16`, PowerShell `7.6.11`, and Git `2.53.0.windows.1`. An exact patch version is not pinned for CI; different SDK patches can change tool normalization.
- The production project targets `net35` and uses the restored Blasphemous package dependencies. The adjacent test project targets `net48` and gets its framework reference assemblies from `Microsoft.NETFramework.ReferenceAssemblies.net48`. The tests run in the .NET Framework xUnit host on Windows; no game installation or mod initialization is required to compile, test, format, or package.
- NuGet restore needs access to feeds containing the declared package versions, or a populated package cache. The hosted workflows run their step logic inline with the runner's PowerShell 7. Only the live release path needs the GitHub CLI (`gh`) and a token with the permissions described below; the hosted workflows install or configure those credentials at run time. Discord delivery is delegated to the pinned `step-security/github-releases-to-discord@v1.20.0` action. No repository PowerShell test suite is required for ordinary local builds; passing a local command does not imply that a hosted workflow has run it.

All generated outputs (`bin/`, `obj/`, `publish/`, and release output directories) are build products and must not be committed. For a clean verification, use a disposable checkout or isolated copy rather than overwriting artifacts already present in a working checkout.

## Build, test, and package

Run these commands from the repository root in PowerShell. They are the same product commands used by the `build-and-test` validation job:

```powershell
dotnet restore .\Blasphemous.CustomSettings.sln
dotnet build .\Blasphemous.CustomSettings.sln --configuration Release --no-restore -p:DeployToGame=false
dotnet test .\Blasphemous.CustomSettings.sln --configuration Release --no-build
```

The solution retains the original production project and its project ID, and adds the adjacent `Blasphemous.CustomSettings.Tests` project plus the separately packaged `Blasphemous.CustomSettings.TestMod` verification probe described below. The production project directly references `Blasphemous.NewbieEltonLibs` `0.2.1` (along with the existing `Blasphemous.GameLibs` `4.0.67` and `Blasphemous.ModdingAPI` `3.0.1` references). The test project directly references the real nested production project; it does not copy, link, stub, or recompile production source.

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

These outcomes were exercised with actual `dotnet build` calls in isolated detached clones against disposable seeded directories, rather than inferred from target text. Unset `DeployToGame` and explicit `false` exited zero and left every seeded file's length and SHA-256 unchanged; supplying a nonexistent path in those modes also exited zero without creating it. With `DeployToGame=true`, blank or whitespace-only `DevFolder` exited nonzero with the nonblank-path diagnostic, while missing and existing-file paths exited nonzero with the existing-directory diagnostic; the missing parent was not created and the file's SHA-256 was unchanged. A valid seeded directory exited zero, replaced both matching stale DLLs with the freshly staged bytes, and preserved unrelated, stale optional-plugin, package-like data, and root sentinel files. Holding the destination data DLL open with `FileShare.None` made the build exit nonzero with `MSB3021` on the second copy: the plugin had already been updated to the staged bytes, the locked data DLL retained its old bytes, extra files survived, and the runtime archive existed. Those are local Windows file-system observations on disposable directories, not a real game-directory deployment or a rollback guarantee.

## Formatting and source integrity

The repository's `.editorconfig` has the same canonical Git blob as the referenced sibling `dev` file (`d546ce49aee61de85ca92c19b73eadf7814b8c7b`). It retains the existing indentation, style, naming, and `end_of_line = crlf` preferences, while the migration changed `insert_final_newline` from `false` to `true`. `.gitattributes` adds `*.cs text eol=crlf` while keeping `* text=auto` for other text, so tracked C# is checked out with CRLF.

Both the `Build` and `Validate PR` workflows expose independent `build-and-test` and `formatting` jobs. The formatting job in each workflow runs Resolve Projects, Check CRLF, Restore, Format Whitespace, and Format Style. Its read-only formatter invocations are exactly:

```powershell
dotnet restore $env:SOLUTION
dotnet format $env:SOLUTION whitespace --verify-no-changes
dotnet format $env:SOLUTION style --severity warn --verify-no-changes
```

At the repository root, the root solution path is `.\Blasphemous.CustomSettings.sln`; substitute it for `$env:SOLUTION` when running locally. The adopted commands do not pass `--no-restore` to `dotnet format`; each runs after the explicit restore. Both formatter steps use `--verify-no-changes`, and style verification uses `--severity warn`. A nonzero result fails its step. The steps never commit, push, comment on a pull request, upload corrected files, or invoke the legacy batch helper. A successful local check does not prove that a hosted run has executed on a particular revision.

The `Check CRLF` step contains the raw-byte gate inline in the workflow rather than calling a repository script. It reads every tracked `.cs` path from `git ls-files -z` and inspects the working-tree bytes. Every non-empty tracked C# file must contain no bare LF, no bare CR, and must end in CRLF. Violations are emitted with `::error::<path>: <reasons>` and a final failure count, and the step exits nonzero. The tracked zero-byte `Blasphemous.CustomSettings/ModEntry.cs` is an explicit, case-sensitive named exemption and is reported as an exemption, not as a checked file. Any other zero-byte tracked C# file is reported as skipped and is not counted as checked; it receives no named exemption. Keep `ModEntry.cs` empty. The reference workflow delegates this check to a script and uses a shorter newline test; inlining it and retaining the final-newline and zero-byte rules are deliberate CustomSettings adaptations required by ADR 0002.

The tracked `dotnet_format.bat` is an unchanged legacy **mutating** helper. It runs `dotnet restore`, then formats whitespace and style (at `--severity info`, excluding `Blasphemous.CustomSettings\obj`) without `--verify-no-changes`, and rewrites files in place. It is not part of the canonical gates above, and none of the hosted workflows calls it. Do not use it as a read-only probe or as a substitute for the CI checks.

## Hosted builds and pull-request validation

The workflow file names, workflow display names, triggers, and independent validation jobs are:

| Workflow file | `name` | Trigger | Jobs |
| --- | --- | --- | --- |
| `.github/workflows/build.yml` | `Build` | `push` to `main` | `build-and-test`, `formatting` |
| `.github/workflows/validate-pr.yml` | `Validate PR` | `pull_request` types `opened`, `synchronize`, `reopened` | `build-and-test`, `formatting` |
| `.github/workflows/discord.yml` | _(not set)_ | `release` type `published` | `discord`, guarded to stable non-draft publications |
| `.github/workflows/release.yml` | `Release` | `push` tags matching `v[0-9]*` or `[0-9]*` | `release` |

The old `validation.yml` and `release-notification.yml` files were removed. The three build/release workflows use `windows-latest`, default shell `pwsh`, `actions/checkout@v7`, and `actions/setup-dotnet@v6` selecting `10.0.x`; their top-level permission is `contents: read`. The `Resolve Projects` steps contain their PowerShell inline, as in the reference workflows. Each requires exactly one root `*.sln` and exactly one `*.csproj` directly under `Blasphemous.CustomSettings`, then writes absolute paths to `GITHUB_ENV`. Discovery errors happen before any export or build command.

- **`Build` and `Validate PR` — `build-and-test`:** runs Checkout Repository, Setup .NET, Resolve Projects, Restore, Build, Test. Restore is `dotnet restore $env:SOLUTION`; build is `dotnet build $env:SOLUTION -c Release --no-restore -p:DeployToGame=false`; test is `dotnet test $env:SOLUTION -c Release --no-build`. It has no formatting step.
- **`Build` and `Validate PR` — `formatting`:** runs Checkout Repository, Setup .NET, Resolve Projects, Check CRLF, Restore, Format Whitespace, Format Style. It has no product build or unit-test step.

The two jobs in each validation workflow declare no `needs:` relationship and report independently. Both have only `contents: read`, receive no repository secrets or OIDC authority, do not opt into deployment (`-p:DeployToGame=false` on build), and do not upload or download artifacts. The product test project is still intentionally test-source-free as described above: a successful `dotnet test` can discover zero tests and only establishes that the test project compiled and the host exited successfully. None of the ordinary validation jobs contains any release drafting, GitHub CLI, NuGet login, or Discord notification logic.

## Tag-driven release and optional NuGet publication

`.github/workflows/release.yml` (`name: Release`) is a single `release` job on `windows-latest`, triggered by pushed tags matching either `v[0-9]*` or `[0-9]*`. The workflow-level permission is `contents: read`; the job has `contents: write` and `id-token: write`, because the same job prepares the GitHub draft and may publish to NuGet. The workflow exposes `NUGET_USERNAME: ${{ secrets.NUGET_USERNAME }}`. All steps below run in that job in this order; there is no separate read-only draft job, artifact handoff, or second job.

1. **Checkout Repository** uses `actions/checkout@v7` with `fetch-depth: 0`.
2. **Setup .NET** uses `actions/setup-dotnet@v6` with `dotnet-version: 10.0.x`.
3. **Validate Tag** runs inline PowerShell against the complete `GITHUB_REF_NAME`. The anchored SemVer 2.0.0 pattern accepts an optional single lowercase `v`, uses only ASCII `[0-9]` for numeric identifiers, and rejects uppercase `V`, doubled prefixes, missing components, malformed identifiers, extra text, and forbidden leading zeroes. Validation uses `-cnotmatch`; normalization uses `-creplace '^v', ''`, so only a lowercase prefix is removed. Stable, prerelease, and build-metadata tags allowed by the grammar are accepted. The step writes `VERSION` to `GITHUB_ENV` and nothing else; it does not set or clear a prerelease flag.
4. **Verify Main Ancestor** runs `git fetch --no-tags origin main` and requires that fetch to exit zero, then runs `git merge-base --is-ancestor $env:GITHUB_SHA origin/main` and throws if the pushed commit is not equal to or an ancestor of the fetched `origin/main`.
5. **Resolve Projects** runs the reference project-discovery PowerShell inline. It writes the resolved absolute `SOLUTION` path to `GITHUB_ENV`; unlike the validation jobs, the release job also discovers the Mod project and writes its absolute path as `MOD_PROJECT`, which is required by the later Pack step.
6. **Restore** runs `dotnet restore $env:SOLUTION`.
7. **Build** runs `dotnet build $env:SOLUTION -c Release --no-restore -p:Version=$env:VERSION -p:GeneratePackageOnBuild=false -p:DeployToGame=false`.
8. **Test** runs `dotnet test $env:SOLUTION -c Release --no-build`.
9. **Pack** runs `dotnet pack $env:MOD_PROJECT -c Release --no-build --output publish/nuget -p:PackageVersion=$env:VERSION`. Packaging-on-build is disabled for the build, and the explicit pack uses the derived version as `PackageVersion`. The commands do not set `IncludeSourceRevisionInInformationalVersion=false`, and the workflow does not run a custom inspection of release assembly versions, archive bytes, or SHA-256 digests.
10. **Read Mod Identity** parses `MOD_PROJECT` as XML, takes the first truthy `PropertyGroup/Title` as `MOD_TITLE` and first truthy `PropertyGroup/TargetName` as `MOD_TARGET_NAME`, fails if either selected value is null or whitespace, and writes both to `GITHUB_ENV`. For the checked-in project these are `Custom Settings` and `CustomSettings`.
11. **Require Release Artifacts** requires `publish/<MOD_TARGET_NAME>.zip` to exist and exactly one `*.nupkg` under `publish/nuget`, then writes their absolute paths as `ZIP_PATH` and `NUPKG_PATH`. It checks presence and count only. The runtime ZIP is the existing MSBuild-packaged `publish/CustomSettings.zip`; the explicit package is in `publish/nuget/`.
12. **Create Or Update Draft Release** runs the release drafting PowerShell inline in this step, with step-scoped `GH_TOKEN: ${{ github.token }}`. The script requires `GITHUB_REF_NAME`, `VERSION`, `MOD_TITLE`, `GITHUB_REPOSITORY`, and `ZIP_PATH`. It constructs the default title `<MOD_TITLE> <VERSION>` and notes `Draft release for tag.` It first requires a nonempty existing file named exactly `CustomSettings.zip`. The bounded operations are described below.
13. **Warn Missing NuGet Username** runs only when `env.NUGET_USERNAME == ''`, emitting `Write-Warning 'NUGET_USERNAME is not set; skipping NuGet login and push.'`.
14. **NuGet Login** runs only when `env.NUGET_USERNAME != ''`, has `id: nuget-login`, uses `NuGet/login@v1`, and passes `user: ${{ env.NUGET_USERNAME }}`.
15. **Push NuGet Package** runs only when `env.NUGET_USERNAME != ''`, exposes `NUGET_API_KEY: ${{ steps.nuget-login.outputs.NUGET_API_KEY }}` only to this step, and runs the push and classification PowerShell inline. It invokes the native push directly, without a shell, and classifies its observed result as described below.

#### Local Release-version observations

The release build and explicit pack were exercised outside GitHub Actions on fresh detached clones, using the workflow's native restore, override build, test-host, and explicit pack commands with tag-derived `VERSION` values. The checked-in project version remained `0.1.0`; each run produced one package in `publish/nuget/`. On Windows with .NET SDK `10.0.401`, the observed outputs were:

| Tag-derived `VERSION` | Generated and compiled `MOD_VERSION`; `AssemblyInformationalVersion` | `AssemblyVersion` / `FileVersion` | `.nuspec` `<version>` | Package filename |
| --- | --- | --- | --- | --- |
| `1.2.3` | `1.2.3`; `1.2.3+<source-revision>` | `1.2.3.0` | `1.2.3` | `Blasphemous.CustomSettings.1.2.3.nupkg` |
| `1.2.3-rc.1` | `1.2.3-rc.1`; `1.2.3-rc.1+<source-revision>` | `1.2.3.0` | `1.2.3-rc.1` | `Blasphemous.CustomSettings.1.2.3-rc.1.nupkg` |
| `1.2.3+exp.sha.5114f85` | `1.2.3+exp.sha.5114f85`; `1.2.3+exp.sha.5114f85.<source-revision>` | `1.2.3.0` | `1.2.3+exp.sha.5114f85` | `Blasphemous.CustomSettings.1.2.3.nupkg` |
| `2.0.0-rc.1+build.7` | `2.0.0-rc.1+build.7`; `2.0.0-rc.1+build.7.<source-revision>` | `2.0.0.0` | `2.0.0-rc.1+build.7` | `Blasphemous.CustomSettings.2.0.0-rc.1.nupkg` |

`<source-revision>` above is the actual lowercase 40-hex-digit commit from the probe checkout; the SDK appended it automatically. Thus `MOD_VERSION` and the nuspec retained the requested prerelease/build metadata, while the NuGet-produced filename normalized away build metadata (`+...`) and retained only the core and prerelease. Reading only the nuspec is insufficient to derive the filename version; the inline `Read-NuGetIdentity` function instead reads the package ID from the root nuspec and derives the normalized target version from the actual `.nupkg` filename. This is a local observation of that SDK and native NuGet client, not a hosted-run result or proof of what any registry currently contains. The local probes did not authenticate to nuget.org, run the workflow's network push path, or observe a live pushed or occupied-version response.

### Draft creation, reuse, and retained state

The inline draft PowerShell uses `gh api --include` for the REST release-by-tag lookup. The release job has `contents: write`, for which GitHub's by-tag endpoint returns both published releases and drafts. It trusts only exit zero with HTTP 200 and one matching release JSON object as an existing release, distinguishes its validated draft flag for source reporting, and trusts only a nonzero exit with HTTP 404 as confirmed absence. Malformed status/header data, other HTTP or transport outcomes, and incomplete release state fail closed before mutation. If REST confirms a published release for the literal tag, the step fails before any title/notes/asset edit or NuGet step.

After confirmed absence, the script creates a draft directly without a second GraphQL lookup. The create command has explicit repository, `--draft`, `--verify-tag`, `--title`, `--notes`, literal tag, and the ZIP. It passes no `--prerelease` or `--latest` flag and attaches no NuGet package. REST read-back must confirm the same literal tag, requested title and notes, draft state, no automatic prerelease marking, exactly the expected ZIP, and no unexpected asset. The script never edits or clears a prerelease selection. A failed create or failed/unsafe read-back throws and does not guess, clean up, edit, publish, or delete; a draft that may exist is retained for inspection.

An existing draft returned by the same REST lookup is reused in place without `gh release edit`: its title, notes, prerelease choice, and other assets are not changed. The inline script inventories assets case-sensitively, visibly warns (via PowerShell `Write-Warning`) with the sorted names of every unexpected asset, and keeps those assets untouched. Case variants of the expected asset and duplicate exact expected names are refused before upload. Immediately before upload the script re-reads the complete release through REST by literal tag and fails if it is no longer the same draft or if its ID, tag, title, notes, prerelease choice, or unexpected-asset inventory changed. Only then does it invoke `gh release upload --clobber --repo ... <literal-tag> <fresh-zip>`, targeting the single expected asset. Read-back again confirms retained state and exactly one expected asset.

`--clobber` is not atomic: replacement can fail after removing or partially replacing the previous asset. Failure is reported with the draft retained, never automatically cleaned up or published. The pre-upload read also cannot eliminate the residual race in which a maintainer publishes or changes the draft after that last read while the separate upload is in flight. GitHub's CLI exposes no conditional test-and-replace for this asset operation. This remaining time-of-check/time-of-use window is a known limitation, not an atomicity claim; inspect any retained or concurrently modified draft before manual publication.

If the draft step fails, later NuGet steps do not run. If draft creation or upload succeeds and NuGet later fails, the draft is retained. There is no rollback, repair, retry, or automatic publication. Local verification exercises the inline workflow logic with isolated fake `gh` results; it does not create or mutate a live GitHub release.

### NuGet publication and occupied versions

NuGet publication is optional and uses OIDC trusted publishing. Configure the repository Actions secret `NUGET_USERNAME` with the account expected by `NuGet/login@v1`; the official action supplies the short-lived key through `steps.nuget-login.outputs.NUGET_API_KEY`. The release workflow still uses its reference empty-string username gates. The inline push step requires a nonblank `NUPKG_PATH` and `NUGET_API_KEY`; absent or whitespace-only key fails before inspecting the package or invoking `dotnet`, rather than becoming an occupied-version success.

Before pushing, the inline script opens the fresh package, requires exactly one root `.nuspec`, reads the package ID, and derives the normalized target version from the actual `<Id>.<normalized-version>.nupkg` filename with strict ASCII SemVer components. This handles normalization such as build metadata that the local pack probe showed is present in the nuspec but absent from the filename; it does not infer which tag or build previously occupied that identity. The script then invokes `dotnet nuget push <full-nupkg-path> --api-key <key-from-env> --source https://api.nuget.org/v3/index.json --skip-duplicate --force-english-output` directly without a shell. The short-lived key is an argument value inherited from the step environment, never a checked-in or long-lived key.

The inline script is written to classify exit zero with the `--skip-duplicate --force-english-output` pushed line or occupied-version line, and to fail closed on nonzero or ambiguous output. The installed NuGet client emits the occupied message as `warn : Package '<path>' already exists at feed '<feed>'.`; the parser accepts that warning prefix as well as the bare message line, but not other prefixes. Only exit zero with the occupied line and no pushed line is treated as occupied. The job then succeeds with a visible warning naming the nuspec package ID and normalized filename version, stating that the effective upload was skipped, that the existing package was not replaced, and that its contents were not verified against this build. The warning explicitly does not attribute the version to the current tag, an alias tag, or any original uploader. A pushed line alone returns success without that warning.

Any nonzero exit fails even if its output resembles an occupied signal; authentication, server, and transport errors are never warning-successes. Exit zero with both signals, neither signal, or missing result is indeterminate and fails. Failure diagnostics are sanitized to replace the API key with `[REDACTED]`. A successful NuGet push can make a package public while its GitHub release remains a manual draft. Local verification uses temporary fixture packages and injected push results; it does not exercise live NuGet publication. During the documented local acceptance, neither a real pushed response nor a real occupied-version response was observed from nuget.org: both remain **NOT RUN**. The supported output shapes are therefore implementation and fixture-test targets, not a claim that a live registry push succeeded or returned the expected warning.

## Optional Discord notification for published releases

`.github/workflows/discord.yml` has no workflow-level `name`. It is triggered only by the GitHub `release` event type `published`. Its single `discord` job declares `permissions: contents: read`, runs on `ubuntu-latest`, and is guarded by `if: ${{ !github.event.release.draft && !github.event.release.prerelease }}`, so it skips draft publications and prerelease publications. Eligible publications are non-draft, non-prerelease releases of any version, including `0.x` and older major versions. The workflow neither creates, publishes, nor edits a release.

Following CustomBackgrounds PR #15, the Discord job uses `step-security/github-releases-to-discord@v1.20.0` to publish a release to Discord. The job does not check out the repository, build, create artifacts, or request OIDC. Only the configuration-check step receives a step-scoped `WEBHOOK_URL: ${{ secrets.WEBHOOK_URL }}`. The workflow keeps the following inline configuration gate before handing a configured webhook to that action:

- **Check Webhook Configuration** runs PowerShell and treats null, empty, and whitespace-only `WEBHOOK_URL` alike as not configured, writing `configured=false` to `GITHUB_OUTPUT`; a nonblank URL writes `configured=true`.
- **Warn Missing Webhook** runs when `steps.webhook.outputs.configured != 'true'`, emits `::warning::WEBHOOK_URL is not set or blank; skipping the Discord notification.`, and succeeds without invoking the action or sending any request. This retains the accepted blank-configuration behavior rather than adopting PR #15's fail-fast `Require Discord webhook URL` step.
- **Notify Discord** runs only when `steps.webhook.outputs.configured == 'true'` and uses `step-security/github-releases-to-discord@v1.20.0` with `webhook_url: ${{ secrets.WEBHOOK_URL }}` and `footer_timestamp: true`, matching PR #15's action reference and inputs. Configure the destination as the Actions secret `WEBHOOK_URL`. The normalization and both conditions are inline in this workflow. No local check downloads or executes the action or sends to a real webhook; actual delivery, its message format, and its failure behavior remain properties of the pinned third-party action and are not verified by local checks.

## Relationship to the PR #15 reference workflows and ADR 0002

The accepted [ADR 0002](docs/adr/0002-template-baseline-migration-boundaries.md) records the baseline safety commitments. The four files under `.github/workflows/` use CustomBackgrounds PR #15 as their structural reference: file names, triggers, runner and action versions, step vocabulary, and native commands follow that PR wherever the accepted CustomSettings requirements do not require an adaptation. The adaptations are deliberately kept inline in the workflow YAML:

- Project discovery searches `Blasphemous.CustomSettings` rather than the sibling Mod directory. The release job also exports `MOD_PROJECT` for the explicit Pack step.
- `Build` retains independent `build-and-test` and `formatting` jobs as required by ADR 0002; PR #15's `Build` runs those checks serially in one `validate` job. `Validate PR` already has the same two independent jobs in both repositories.
- The raw-byte CRLF gate is inline and preserves the final-newline and zero-byte rules instead of calling PR #15's repository script.
- `Validate Tag` retains strict ASCII and case-sensitive matching and writes only `VERSION`. The reference uses a case-insensitive PowerShell match and also derives a `PRERELEASE` output; CustomSettings must not classify or flag a draft prerelease automatically.
- Draft preparation uses bounded inline PowerShell instead of raw `gh release edit`/`create` flags so a rerun preserves an existing draft's title, notes, prerelease choice, and unexpected assets.
- NuGet push uses inline native-process capture and explicit output classification so an occupied version becomes the required visible warning-success and ambiguous output fails closed.
- Discord uses the reference pinned action and inputs, but keeps the inline whitespace-aware warning/skip gate required for absent or blank `WEBHOOK_URL`, rather than the reference's fail-fast shell guard.

All release PowerShell, including `Invoke-NativeProcess`, the draft functions, `Read-NuGetIdentity`, and the push classifier, is defined directly in the relevant `release.yml` step. No standalone PowerShell script or PowerShell contract-test suite is checked in, and no workflow calls one. ADR 0002 remains an accepted historical decision record; these implementation details do not rewrite its decisions. Local fixture checks of the inline blocks do not establish that GitHub Actions, the third-party Discord action, GitHub Releases, NuGet, or a live webhook behaved as observed in a hosted run.

## In-game verification test mod

The solution also builds `Blasphemous.CustomSettings.TestMod`, a separate `net35` startup probe for Blasphemous 1. Following the merged [CustomBackgrounds test-mod PR #40](https://github.com/EltonZhang777/Blasphemous.CustomBackgrounds/pull/40) and the later [Stats verification probe](https://github.com/EltonZhang777/Blasphemous.Framework.Stats/commit/92bbc4757888fdae7266bcb19ada1de86cce6c45), it creates one otherwise empty `BlasMod` and logs `[Blasphemous.CustomSettings.TestMod] STARTUP_READY` after BepInEx starts it. It has no settings registrations, commands, configuration, patches, gameplay behavior, or calls to the CustomSettings API.

A Release build writes `Blasphemous.CustomSettings.TestMod/publish/Blasphemous.CustomSettings.TestMod.zip`. The archive contains exactly three DLLs: the fresh probe, the `CustomSettings.dll` produced by the same build, and the restored `Blasphemous.NewbieEltonLibs` `0.2.1` runtime dependency. It preserves the production relative layout: the first two are under `plugins/` and the bundled dependency is under `data/`. Neither the probe nor its archive enters `publish/CustomSettings.zip`, the production NuGet package, or ordinary deployment targets. The probe is intended for controlled runtime verification, not normal installation.

See [ADR 0003](docs/adr/0003-separate-in-game-verification-test-mod.md) for the identity, packaging, dependency boundary, and cleanup rules. The [2026-12-25 startup smoke record](docs/verification/2026-12-25-test-mod-startup-smoke.md) separates observed local checks and one real startup from unverified API, UI, save, gameplay, and distribution-combination claims.

## Documentation heritage and untouched inputs

[ADR 0002](docs/adr/0002-template-baseline-migration-boundaries.md) is the accepted record of these migration boundaries and is preserved as accepted; [ADR 0001](docs/adr/0001-custom-settings-localization-boundary.md) remains the untouched localization decision and is not reopened. `CONTEXT.md` retains its Chinese domain vocabulary and operating terminology, the root agent and tracker instructions remain in force, and no new glossary term was invented for this migration. New and materially rewritten project prose is English, while intentionally preserved Chinese material remains Chinese.

[docs/spec/menu-api-spec.md](docs/spec/menu-api-spec.md) is a legacy Chinese API specification with some embedded English technical terms. Its original body, terminology, and layout are preserved unchanged. It now begins with a clearly marked additive English historical status banner. That mixture is intentional: the document records an earlier unimplemented design superseded by the current implementation and is **not the current API contract**, and the file is not a fully English translation.
