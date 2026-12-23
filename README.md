# Blasphemous.CustomSettings
A Blasphemous 1 mod that allows other mods to customize settings tabs.

This is the maintenance guide for the migrated project baseline. The governing migration decisions are recorded in [ADR 0002](docs/adr/0002-template-baseline-migration-boundaries.md). The mod is still the nested `net35` project under `Blasphemous.CustomSettings/`; its identity, dependencies, and gameplay code were not replaced by the migration.

## Prerequisites and supported tooling

- **Windows** is the supported build, test, formatting, and packaging environment. The hosted validation workflows use GitHub's `windows-latest` runner and PowerShell.
- The **.NET 10 SDK** is the build orchestrator. The hosted workflows select the floating `10.0.x` SDK through `actions/setup-dotnet@v6`. Local observations recorded for this baseline used .NET SDK `10.0.401`, runtime `10.0.16`, PowerShell `7.6.11`, and Git `2.53.0.windows.1`. An exact patch version is not pinned for CI; different SDK patches can change tool normalization.
- The production project targets `net35` and uses the restored Blasphemous package dependencies. The adjacent test project targets `net48` and gets its framework reference assemblies from `Microsoft.NETFramework.ReferenceAssemblies.net48`. The tests run in the .NET Framework xUnit host on Windows; no game installation or mod initialization is required to compile, test, format, or package.
- NuGet restore needs access to feeds containing the declared package versions, or a populated package cache. Use PowerShell 7.2 or later to run the release-helper tests, which declare `#requires -Version 7.2`; the hosted workflows use `pwsh` on Windows. Only the release path needs the GitHub CLI (`gh`) and a token with the permissions described below.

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

The repository keeps its existing `.editorconfig` indentation, whitespace, style, and naming preferences. The migration changed `insert_final_newline` to `true` and retained the existing `end_of_line = crlf` preference needed for the contract; it did not import a new style policy or raise diagnostics wholesale. `.gitattributes` keeps `* text=auto` for other text and assigns `*.cs text eol=crlf`, so tracked C# is checked out with CRLF.

The formatting job first reads the raw bytes of every tracked `.cs` file in the working tree. Every non-empty tracked C# file must contain no bare LF, no bare CR, and must end in CRLF. Violations are reported with their paths and counts and make the job exit nonzero. The tracked zero-byte `Blasphemous.CustomSettings/ModEntry.cs` is intentionally preserved exactly empty and is the explicit named zero-byte exemption. It is reported as an exemption, not as a file whose contents passed a newline check. The raw gate reports any other zero-byte tracked C# file as skipped and does not count it as checked; it does not give it the named exemption. The formatter tool's own handling of empty files is not a substitute for this contract. Keep `ModEntry.cs` empty.

After restoring the solution, the canonical read-only formatter checks are:

```powershell
dotnet format whitespace .\Blasphemous.CustomSettings.sln --no-restore --verify-no-changes
dotnet format style .\Blasphemous.CustomSettings.sln --no-restore --severity warn --verify-no-changes
```

Both checks use `--verify-no-changes`; style verification runs at `warn` severity, not `info`. They run only after the raw newline gate, so a formatter cannot repair what the byte gate rejects. A successful whitespace or style check means the already-present tree satisfies the retained policy; it is not permission for CI to rewrite files. The format steps never commit, push, comment on a pull request, upload corrected files, or invoke the legacy batch helper.

The tracked `dotnet_format.bat` is an unchanged legacy **mutating** helper. It runs `dotnet restore`, then formats whitespace and style (at `--severity info`, excluding `Blasphemous.CustomSettings\obj`) without `--verify-no-changes`. It restores and rewrites files in place. It is not part of the canonical checks above, and neither hosted job calls it. Do not use it as a read-only probe or as a substitute for the canonical gate.

## Hosted validation

`.github/workflows/validation.yml` is read-only validation for ordinary changes. It has two independent jobs on `windows-latest`, pinned to official maintained actions (`actions/checkout@v7` and `actions/setup-dotnet@v6` with `10.0.x`). Both jobs use PowerShell, and neither declares `needs`, so build/test and formatting results are reported separately.

- **Push:** only pushes to `main`. Release tags do not run this ordinary validation workflow; tag pushes use the release workflow.
- **Pull request:** only `opened`, `synchronize`, and `reopened`; there is no branch, path, or ignore filter. Every target branch is covered and draft pull requests are included. Draft-state transitions or text edits alone do not add other activity types.
- **`build-and-test`:** runs the restore, Release build with `-p:DeployToGame=false`, and `dotnet test --configuration Release --no-build` commands shown above. Tests run from the built solution without an implicit rebuild and without deploying.
- **`formatting`:** runs the raw tracked-C# newline gate, restores, then runs the two read-only formatter commands shown above, each checking the actual exit code.

Top-level permissions are `contents: read`; jobs add no write scopes. Validation receives no repository or Actions secrets, no OIDC token authority (`id-token` is absent), no deployment opt-in, and no cross-workflow artifact trust. It contains no release, publication, notification, or commit action. Static inspection of these definitions and successful local commands do not establish that GitHub-hosted runs have executed on a particular repository revision.

## Tag-driven release preparation

`.github/workflows/release.yml` runs on tag pushes (the trigger selects pushed tags, and malformed names fail validation). It prepares a GitHub **draft** release and optionally publishes NuGet; it never publishes a GitHub release. The top-level workflow permission is `contents: read`, and write authority is scoped to the draft-preparation job.

### Tag grammar and ancestry

Before any build or external write, `ConvertTo-ReleaseVersion` validates the complete literal tag as full SemVer 2.0.0 with at most one optional lowercase leading `v`. Accepted forms are `major.minor.patch` with an optional `-prerelease` and optional `+build` metadata, using the SemVer 2.0.0 identifier rules. Thus forms such as `1.2.3`, `v1.2.3`, `1.2.3-rc.1`, `1.2.3+build.7`, and `v1.2.3-rc.1+build.7` are grammatically valid. Uppercase `V`, a doubled prefix, a missing component, malformed or empty identifiers, leading zeros where forbidden, non-ASCII digits, whitespace, and trailing characters are rejected. The helper removes only the one optional lowercase `v`; it does not otherwise parse or normalize the version at this stage. The literal tag is kept for GitHub lookups and checkout identity.

`Resolve-ReleaseAncestry` freshly fetches `origin/main`, resolves the pushed tag's commit and the checked-out `HEAD`, and requires them to be the same commit. It then requires that commit to be an ancestor of (or equal to) the freshly fetched `origin/main`, not necessarily its tip. A tag on a divergent or unreferenced commit fails before packaging or publication effects. A repository whose current `dev` commit is ahead of and not an ancestor of `main` is expected to fail this check on that commit; the release workflow does not merge, push, or weaken reachability. The check runs again immediately before GitHub draft handling so a changed `origin/main` is considered again.

### Release-only version and title

The checked-in project `<Version>` remains `0.1.0`, and release automation never edits the project file. For a qualifying tag, the derived release version (the literal tag minus at most one leading lowercase `v`, retaining prerelease and build text) is passed only to the release commands as `-p:Version=<derived version>`. The workflow prepares a Release build with packaging-on-build disabled and deployment disabled, tests the already built output, and explicitly packs exactly once:

```powershell
dotnet restore Blasphemous.CustomSettings.sln
dotnet build Blasphemous.CustomSettings.sln --configuration Release --no-restore -p:Version=$env:RELEASE_VERSION -p:GeneratePackageOnBuild=false -p:DeployToGame=false -p:IncludeSourceRevisionInInformationalVersion=false
dotnet test Blasphemous.CustomSettings.sln --configuration Release --no-build --no-restore -p:Version=$env:RELEASE_VERSION -p:GeneratePackageOnBuild=false -p:DeployToGame=false -p:IncludeSourceRevisionInInformationalVersion=false
dotnet pack Blasphemous.CustomSettings/Blasphemous.CustomSettings.csproj --configuration Release --no-build --no-restore --output artifacts/release/package -p:Version=$env:RELEASE_VERSION -p:GeneratePackageOnBuild=false -p:DeployToGame=false -p:IncludeSourceRevisionInInformationalVersion=false
```

The standard `IncludeSourceRevisionInInformationalVersion=false` property is release-only here: without it this SDK can append the Git source revision to informational/product versions in a real checkout. The fresh runtime ZIP remains `publish/CustomSettings.zip`. The explicit NuGet package goes to `artifacts/release/package/` on the runner. Validation helpers compare the ZIP's two entries with the freshly built plugin and restored data, inspect the explicit package's entries, identity, XML documentation, dependency metadata, and content hashes, and check generated `ModInfo.cs` plus compiled assembly metadata. The checked-in project still says `0.1.0`; an ordinary local build therefore intentionally reports `0.1.0`, while a qualifying release build reports the tag-derived version. The release package is built from the same override and is handed only to the optional NuGet job, never attached to GitHub.

The draft title is `Custom Settings <version>` using the project's `Title` and the raw tag-derived version, with no leading `v`. For example, tag `v1.2.3` gives version `1.2.3` and title `Custom Settings 1.2.3`. A prerelease or build suffix remains in the title even where another tool normalizes its own fields.

### Version normalization and observed scope

Tag parsing is deliberately stricter than assuming every downstream tool preserves every string. The expected mapping encoded in and enforced by the release helpers is:

| Tag-derived version | AssemblyVersion / FileVersion | InformationalVersion, ProductVersion, ModInfoVersion, nuspec version | Expected NuGet package filename form |
| --- | --- | --- | --- |
| `1.2.3` | `1.2.3.0` | `1.2.3` | `Blasphemous.CustomSettings.1.2.3.nupkg` |
| `1.2.3-rc.1` | `1.2.3.0` | `1.2.3-rc.1` | `Blasphemous.CustomSettings.1.2.3-rc.1.nupkg` |
| `1.2.3+build.1848` | `1.2.3.0` | `1.2.3+build.1848` | `Blasphemous.CustomSettings.1.2.3.nupkg` |
| `2.0.0-rc.1+exp.sha.5114f85` | `2.0.0.0` | `2.0.0-rc.1+exp.sha.5114f85` | `Blasphemous.CustomSettings.2.0.0-rc.1.nupkg` |

In words: assembly and file versions use the numeric four-part `major.minor.patch.0` form; generated `ModInfo`, informational/product metadata, and the `.nuspec` retain the raw tag-derived version; only the NuGet package **filename** drops `+build metadata`, while retaining prerelease text. The end-to-end release observation recorded for this baseline was a real Release build for `v1.2.3-rc.1+build.7` on Windows with .NET SDK `10.0.401` and PowerShell `7.6.11` in a clean Git checkout. It showed assembly/file version `1.2.3.0`, raw informational/product/ModInfo/nuspec version `1.2.3-rc.1+build.7`, and package filename `Blasphemous.CustomSettings.1.2.3-rc.1.nupkg`. That single compound prerelease-plus-build case is the actual tag-driven artifact observation; the stable-only, prerelease-only, and build-only rows above are expected-model cases exercised by helper fixtures, not separately recorded end-to-end release artifacts. More generally, this is an observation on that toolchain, not a claim about every SDK patch or every SemVer identifier. CI floats `10.0.x`. The verifier compares actual compiled and packed outputs with the expected mapping and fails visibly on a different normalization; do not assume byte-for-byte preservation, silently weaken the tag grammar, or treat an unexpected toolchain result as certified. The observed package contract for the release also includes exactly one `.nupkg`, the generated framework XML docs, expected identity/dependencies, and no symbols, tests, or extra files.

### Draft creation, safe reuse, and failure retention

The `prepare-draft` job uses `contents: write` and a non-persisted checkout credential for its scoped token. It checks the literal tag's existing GitHub release through the GitHub CLI before modifying anything. Only the current, verified runtime ZIP is attached, under the filename `CustomSettings.zip`.

- **Fresh release:** if no release exists, the workflow creates a draft titled `Custom Settings <version>` with empty notes, draft state, the tool's default non-prerelease state, and the fresh ZIP attached. It never publishes the release and never edits the prerelease flag. Whether to publish and whether to mark a release as a prerelease remain manual maintainer decisions.
- **Already-published tag:** if the literal tag already has a published release, the workflow refuses before changing its title or assets and before NuGet publication. It does not delete or replace that release.
- **Existing draft reuse:** for an existing draft with the same literal tag, only the expected `CustomSettings.zip` asset is replaced with the fresh artifact (or added if it is absent). The existing title, notes, manual prerelease flag, and every other asset are preserved. Unexpected assets are reported visibly by name and left untouched; they are never deleted. A case-variant duplicate of the expected asset, multiple exact copies, or other ambiguous/unverifiable draft state fails closed before upload rather than guessing. Upload uses `gh release upload --clobber` only on that expected asset. That replacement is not assumed atomic: a reported upload failure can mean the previous ZIP was removed and the replacement is missing or incomplete. A readback checks release fields and the asset inventory, but the helper does not hash the remote asset.
- **Later failure:** if creation, upload, readback, or any later workflow step fails, the run fails, but the draft already created or updated is retained. There is no automatic draft deletion, repair, cleanup, or publication. The retained draft may be incomplete, may lack a usable replacement ZIP, or may contain unexpected assets and is not automatically safe to publish. Review it manually. A NuGet authentication or push failure after successful draft preparation likewise leaves the GitHub draft in place and fails the workflow.

GitHub CLI response parsing treats only explicit, well-formed evidence as absence or draft state; malformed responses, authentication/transport failures, and contradictions fail closed. These lifecycle controls are exercised locally with fake `gh` responses. Real GitHub draft creation/reuse and live `gh` behavior require separately authorized execution and are not proven by local checks.

## Optional NuGet publication with OIDC

The `publish-nuget` job depends on `prepare-draft` and runs only after that job succeeds. Configure the repository Actions secret `NUGET_USERNAME` with the user expected by the official `NuGet/login@v1` OIDC trusted-publishing action. The job requests `id-token: write` and `contents: read`; draft preparation has no OIDC authority. The official action supplies a short-lived `NUGET_API_KEY` only to the final push step's environment. No long-lived NuGet API key is stored or passed on the command line, and credentials are redacted or never printed.

The static source is fixed to `https://api.nuget.org/v3/index.json`; it is not configurable through a workflow input or environment override. The publisher downloads the same-run workflow artifact for the single explicit `.nupkg`, verifies its expected filename, SHA-256 digest supplied by the prepare job, identity, metadata, and exact package contents without rebuilding it, and pushes that package. Stable, prerelease, and build-metadata tags all use this same path. The package is never attached to the GitHub release.

- **Missing or blank username:** if `NUGET_USERNAME` is absent, empty, or whitespace, configuration emits a visible warning that optional NuGet trusted publishing is being skipped. No OIDC login or package push is attempted, no NuGet package is published or attached, and the prepared GitHub draft job can still succeed. This is the only successful skip.
- **Successful push:** a recognized successful `dotnet nuget push` result reports the pushed outcome. Stable and prerelease packages can both be published immediately after draft preparation. NuGet has no draft state: a prerelease package can become publicly visible and persistent at the feed while its GitHub release is still a manually controlled draft. Publication is not approval of the GitHub draft.
- **Occupied normalized version:** NuGet receives `dotnet nuget push ... --skip-duplicate --force-english-output`. With an already occupied normalized target package version, trusted tool output is interpreted as success-without-upload, not as proof of a new push. The helper emits a warning naming only the package ID `Blasphemous.CustomSettings` and its normalized target version, reports that the effective upload was skipped, and succeeds without replacing or verifying the existing package contents against this build. This applies uniformly to same-tag reruns, different tags that normalize to the same version, and metadata/build collisions such as the filename mapping above. It does not guess which tag created the occupant, invent an alias, or claim content equivalence. Missing short-lived credentials, digest/content mismatches, and ambiguous/unrecognized output fail before or instead of being mislabeled as a duplicate.
- **Real failures:** authentication failures, network errors, and non-duplicate push failures exit nonzero and fail the publishing job and overall workflow run even when duplicate skipping is requested. They are never converted to a warning or successful skip. Because draft preparation already succeeded, such a failure leaves the GitHub draft retained as described above.

The tool observation behind the occupied-version handling was made with .NET SDK `10.0.401` / NuGet client `7.6.0` against an isolated loopback HTTP stub using the same push options: a created response produced exit 0 with `Your package was pushed.`, an HTTP 409 conflict with `--skip-duplicate` produced exit 0 with `Package '<path>' already exists at feed '<feed>'.`, and HTTP 401, 403, and 500 exited nonzero. The release helpers use only recognized push/duplicate signals from the captured outcome. Those local observations are not evidence of authentication to or publication on live nuget.org; real OIDC exchange, registry authorization, live duplicate behavior, and any public package require separately authorized external execution.

## Optional Discord notification for published releases

`.github/workflows/release-notification.yml` is a separate workflow triggered only by the GitHub `release` event type `published`. It is not triggered by tag pushes and is independent of NuGet publishing. The job runs only when the actual event satisfies all of: event name `release`, action `published`, `release.draft == false`, and `release.prerelease == false`. Every stable version, including all `0.x` releases, is eligible; there is no major-version cutoff. A draft publication event or a prerelease fails that job condition, so no community notification is sent for them. The workflow neither publishes a release nor changes its draft/prerelease flags.

Permissions are `contents: read` at workflow and job level. It uses a Windows runner and stock `curl.exe`; it does not check out or build the repository, create artifacts, request OIDC, write to the repository or release, or edit release metadata. Only its own `WEBHOOK_URL` Actions secret is exposed to the request step's environment; the release name and release URL are supplied separately as expected release metadata. Configure `WEBHOOK_URL` as the Discord webhook URL.

- **Missing or blank webhook:** an absent, empty, or whitespace-only `WEBHOOK_URL` emits a visible `::warning` naming the skipped Discord notification integration and stating that no HTTP request was made. The step and job succeed without sending anything. This is a configured-absent skip, not a delivery claim.
- **Accepted stable release:** the script checks the event and release fields again, rejects non-HTTPS or malformed URLs (including embedded credentials or whitespace/control characters), and accepts a nonblank release name and valid absolute HTTPS release URL. It sends one concise JSON payload whose content is the release name and release URL on two lines; `allowed_mentions` disables mention parsing. The untrusted GitHub release body and unrelated metadata are not included. The webhook URL is supplied to `curl.exe` through stdin as a curl config (`--config -`), not on the command line, with ambient curl config disabled, HTTPS only, globbing off, silent/fail mode, and bounded connect/maximum times. The temporary payload is removed afterward.
- **Configured failure:** invalid webhook/release configuration fails before transport. A non-2xx HTTP response, network/transport failure, curl start failure, or malformed transport result fails the job visibly with an allowlisted diagnostic and never prints the webhook URL, request headers, secret material, or raw response bodies. A 2xx HTTP result is logged only with its status code as a sent notification; it does not prove client-side Discord delivery. A missing webhook is the only successful skip.

The notification tests shadow `curl.exe` with an in-process fake transport and use a synthetic webhook. They verify payload shape, eligibility, and sanitized failure handling without network access. No real Discord webhook was configured or called for migration verification, so actual hosted delivery remains unverified until an authorized real publication is observed.

## Documentation heritage and untouched inputs

[ADR 0002](docs/adr/0002-template-baseline-migration-boundaries.md) is the accepted record of these migration boundaries and is preserved as accepted; [ADR 0001](docs/adr/0001-custom-settings-localization-boundary.md) remains the untouched localization decision and is not reopened. `CONTEXT.md` retains its Chinese domain vocabulary and operating terminology, the root agent and tracker instructions remain in force, and no new glossary term was invented for this migration. New and materially rewritten project prose is English, while intentionally preserved Chinese material remains Chinese.

[docs/spec/menu-api-spec.md](docs/spec/menu-api-spec.md) is a legacy Chinese API specification with some embedded English technical terms. Its original body, terminology, and layout are preserved unchanged. It now begins with a clearly marked additive English historical status banner. That mixture is intentional: the document records an earlier unimplemented design superseded by the current implementation and is **not the current API contract**, and the file is not a fully English translation.
