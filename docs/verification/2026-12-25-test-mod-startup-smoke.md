# Test Mod startup smoke verification — 2026-12-25

## Result and scope

The bounded smoke was **observed successfully** for the rebuilt main plugin and the new empty startup probe in the configured developer profile. This is mixed-dependency-version startup evidence only. It is not a test of settings registration, menu injection, CustomSettings API calls, saves, or gameplay, and it does not establish that the archive's bundled `0.2.1` dependency works as a distribution combination.

The repository owner confirmed the implementation, the single launch, the dependency boundary, and the hash-gated cleanup before implementation began. The implementation lives in the separate `.wt/feat-custom-settings-test-mod` worktree, branched from `dev` commit `2c4bb385f6b56bfe180aa5ccdd04d5a914984fcf`. Nothing was committed or pushed, and no hosted workflow was run.

## Local gates

All local gates passed before the profile was changed:

| Check | Observed result |
| --- | --- |
| `dotnet restore .\Blasphemous.CustomSettings.sln` | Exit `0`; restored the three solution projects. |
| `dotnet build .\Blasphemous.CustomSettings.sln --configuration Release --no-restore -p:DeployToGame=false` | Exit `0`; zero warnings and zero errors. Packaging ran locally; product deployment was disabled. |
| `dotnet test .\Blasphemous.CustomSettings.sln --configuration Release --no-build` | Exit `0`; the host explicitly discovered no tests. This checks the empty test entry, not product behavior. |
| `dotnet format .\Blasphemous.CustomSettings.sln whitespace --verify-no-changes` and `dotnet format .\Blasphemous.CustomSettings.sln style --severity warn --verify-no-changes` | Both exited `0` without changing files. |
| Raw-byte C# CRLF check | Checked 15 nonempty tracked or new C# files, recorded one named zero-byte exemption, and found zero violations. `git diff --check` also reported no errors. |

The new probe builds for `net35` and has assembly identity `Blasphemous.CustomSettings.TestMod, Version=0.1.0.0`. The production project was not edited: its source, references, runtime behavior, and pack-on-build setting remain unchanged.

### Produced archives

The production archive was rebuilt with the same two-entry contract:

| Archive entry | Bytes | SHA-256 |
| --- | ---: | --- |
| `data/Blasphemous.NewbieEltonLibs.dll` | 29696 | `731E1591AA860D75B76B74E9B773250D09D86AE6A8DB35AD072F9FB00C919415` |
| `plugins/CustomSettings.dll` | 40448 | `F5868889D6BA5353049C44B0D8282EC9FE3DF94548A809D0B273A230EC57100A` |

The separate `Blasphemous.CustomSettings.TestMod/publish/Blasphemous.CustomSettings.TestMod.zip` contained exactly three entries:

| Archive entry | Bytes | SHA-256 |
| --- | ---: | --- |
| `data/Blasphemous.NewbieEltonLibs.dll` | 29696 | `731E1591AA860D75B76B74E9B773250D09D86AE6A8DB35AD072F9FB00C919415` |
| `plugins/Blasphemous.CustomSettings.TestMod.dll` | 6144 | `0840E2C1FBAFF73C2B1B88C13900AC7A32CF0B0F03308F2FF81EBE8331C64449` |
| `plugins/CustomSettings.dll` | 40448 | `F5868889D6BA5353049C44B0D8282EC9FE3DF94548A809D0B273A230EC57100A` |

Each entry was byte-identical to its source: the new probe from the verification project's Release output, and the main DLL and resolved `0.2.1` dependency from the corresponding Release output and restored package. The main DLL in both archives came from this worktree's build, not from older artifacts in the root checkout. No symbols, documentation XML, unrelated copy-local dependencies, or probe NuGet package entered the verification ZIP.

The production build still emitted `Blasphemous.CustomSettings/bin/Release/Blasphemous.CustomSettings.0.1.0.nupkg`. Its six standard package parts include only `lib/net35/CustomSettings.dll` and the product's generated API XML under `lib/net35/`; its `.NETFramework3.5` dependency group still names GameLibs `4.0.67`, ModdingAPI `3.0.1`, and NewbieEltonLibs `0.2.1`. No test assembly or second NuGet package was produced. These are local build and inspection results, not a publication.

## One authorized launch

### Pre-run gates and inputs

The configured profile was `C:\Users\28090\Desktop\Games\Games\versions_of_blasphemous_1\渎神_mod测试_开发中mod`. A baseline captured at `2026-12-25 14:52:53 UTC` covered 535 files under `Modding`, 23 under `BepInEx`, and 127 under the Unity data directory. The earlier BepInEx and Unity logs were copied aside before launch.

Before deployment the operator verified that no game process was running, neither `Modding/plugins/Blasphemous.CustomSettings.TestMod.dll` nor `Modding/plugins/CustomSettings.dll` existed, and both pre-existing shared libraries were unchanged:

- `Modding/plugins/Blasphemous.NewbieEltonLibs.dll`: 65536 bytes, SHA-256 `79F362EA4DD2402C99F06401CF80C800985E90E5EBA46F22BB709F27AE7C2761`.
- `Modding/data/Blasphemous.NewbieEltonLibs.dll`: 65536 bytes, the same SHA-256.

The modding helper's dry run planned exactly two writes, the new probe and rebuilt `CustomSettings.dll` under `plugins/`. The real run used only the two DLLs extracted from the audited archive into a filtered directory, whose hashes matched the table above. It did not deploy the archive's `data/` entry.

### Observation

There was one launch attempt, tracked as helper session `df5a519975a74953b3f549c854cba380`, process ID `24936`. The helper recorded the launch at `2026-12-25 14:53:34 UTC`; its startup gate reported `mod_loaded`, `ready`, and `loaded`. After the process exited, the helper captured a complete snapshot at `2026-12-25 14:55:05 UTC` with process state `exited`. Both sources were copied successfully:

| Final evidence snapshot | Bytes | Lines | SHA-256 |
| --- | ---: | ---: | --- |
| BepInEx `LogOutput.log` | 43499 | 527 | `E49DB8D4742F6CDE848E7E7075EFFD143BEC1AB0F3EE63F1B9F8A623D5EAC716` |
| Unity `output_log.txt` | 52274 | 788 | `41CA2E9D2DA13249F1FF711BDE9050D614330C5AE460B45BC4AC79E5F23D0B7D` |

The following records are in that post-exit BepInEx snapshot:

- Lines 20–21: BepInEx loaded `[Custom Settings 0.1.0]` and `[Custom Settings Test Mod 0.1.0]`.
- Lines 41–42: ModdingAPI registered `Blasphemous.CustomSettings (0.1.0)` and `Blasphemous.CustomSettings.TestMod (0.1.0)`.
- Line 43: the probe emitted the complete marker `[Info   :Custom Settings Test Mod] [Blasphemous.CustomSettings.TestMod] STARTUP_READY`.
- Line 450: ModdingAPI reported `All mods initialized!`; line 470 reported `Loaded level MainMenu`; line 473 contained the rebuilt main plugin's `Settings menu registrations: 0 options, 0 tabs`.

The zero registrations are consistent with an intentionally empty probe and are not a test that registration or settings injection works. The run's logs were not error-free: they also contain diagnostics attributed to other installed plugins, including the Level Framework Extended level-edit parse error (line 74) and the Level Framework missing-creator error (line 483). Those same two errors already appeared in the saved pre-run BepInEx log. No error or stack trace in the final snapshot was attributed by the loggers to `Custom Settings` or `Custom Settings Test Mod`.

### Stop attempts and exit

A first helper snapshot without a stop decision reported the tracked process still running and requested approval for an ordinary stop. It captured no logs. The approved ordinary-stop snapshot then reported `Normal stop failed` and requested a separate force-stop decision; it also captured no logs. No force stop was approved or attempted. The tracked process subsequently exited on its own. A final snapshot invocation with `--force-stop-decision decline` declined force stopping; the helper observed that the process had exited and recorded the complete snapshot above. Graceful shutdown behavior was not established.

### Cleanup and retained changes

After independently confirming that no `Blasphemous` process remained, cleanup moved only the two newly deployed DLLs out of the profile and into the temporary evidence directory. Each file's SHA-256 was checked against its deployed hash before and after the move. Both original target paths are now absent; neither was overwritten or rewritten during the run. The two shared libraries were not moved, overwritten, or rewritten and still had their original 65536-byte SHA-256 `79F362EA4DD2402C99F06401CF80C800985E90E5EBA46F22BB709F27AE7C2761` after cleanup.

Comparing the post-cleanup profile with the pre-run baseline produced these bounded results:

| Scope | Observed retained state |
| --- | --- |
| `Modding` | All 535 baseline files are byte-identical. No files remain that were added by this smoke. No CustomSettings-owned runtime data or other mod configuration change was detected in this tree. |
| `BepInEx` | 20 of 23 baseline files are unchanged; no files were added or removed. `LogOutput.log` is the new run log above. The type-loader cache `cache/chainloader_typeloader.dat` changed hash at the same 5131-byte length, and `cache/harmony_interop_cache.dat` changed from 9381 to 9670 bytes. |
| Unity data directory | The new `output_log.txt` replaced the prior log; the old copy is preserved outside the profile. The runtime added an `Analytics/ArchivedEvents/179821046100002.867c8d51/` set (`e`, `g`, `s`) and removed the baseline `Analytics/ArchivedEvents/179820444300002.b698bb8c/` set. The other 123 baseline files are byte-identical. |

All runtime log, cache, and analytics changes shown above were left in place as evidence or runtime state. Only the two hash-matching added DLLs were moved out. Other mods' data was not rolled back, and no claim is made about paths outside the three inspected scopes.

## Evidence location and limits

Pre-run logs, the baseline inventory, archive audit, helper output, final snapshots, moved DLLs, cleanup result, and post-cleanup diff were retained locally outside the repository. The evidence root during this verification was `C:\Users\28090\AppData\Local\Temp\customsettings-testmod-smoke-2c4bb38-20261225`; the helper also retained the session manifest and its two snapshots under its local sessions directory. These temporary artifacts are evidence for this observation, not tracked deliverables.

This record establishes one thing only: the new empty probe and the freshly rebuilt main plugin loaded and registered in that developer profile, the probe executed its startup marker, and the authorized DLL cleanup completed. It does **not** establish the bundled-`0.2.1` distribution combination in a clean profile, standalone probe behavior in isolation from other installed mods, graceful shutdown, settings registration or injection, menu navigation, persistence, API behavior, or gameplay. No second launch was attempted.
