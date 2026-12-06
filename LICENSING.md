# Licensing

NetRunner is a fork of [PhoneClaw](https://github.com/kellyvv/PhoneClaw). The repository therefore holds work under two licenses, decided file by file.

| Files | License | Copyright |
| --- | --- | --- |
| NetRunner's original files, listed in [`Docs/licensing/cpal-paths.txt`](Docs/licensing/cpal-paths.txt) | [CPAL-1.0](LICENSES/CPAL-1.0.txt) with required attribution | R. Quincy Jones |
| Everything that came from PhoneClaw, including NetRunner's changes to those files | [Apache-2.0](LICENSE) | kellyvv (PhoneClaw), with NetRunner's changes contributed under the same license |
| Third-party packages in `Packages/`, `LocalPackages/`, `Frameworks/` and `App/OrbWebAssets/three/` | The license in each directory | Their authors |

To see which license covers a file:

```bash
python3 Scripts/netrunner_license_map.py --which UI/NetRunnerRoot.swift
```

## Why the split

PhoneClaw is Apache-2.0, and that license stays with its code. NetRunner's licensing applies only to NetRunner's own original files: it does not and cannot change the terms of anything PhoneClaw wrote. A file that existed in PhoneClaw when NetRunner forked (commit `31bf61d`) stays Apache-2.0 even where NetRunner has rewritten much of it, so no file carries two licenses. The one exception is artwork that NetRunner replaced outright under the same file name (the app icon), which is marked `cpal-replaced` in the map.

`Scripts/netrunner_license_map.py --check` runs in CI. It fails if a map entry covers a PhoneClaw file, if a file added since the fork is not classified, or if the attribution text drifts.

## CPAL-1.0 attribution (Exhibit B)

| Field | Value |
| --- | --- |
| Attribution Copyright Notice | Copyright (c) 2026 R. Quincy Jones |
| Attribution Phrase | NetRunner — Developed by R. Quincy Jones. |
| Attribution URL | https://github.com/CoinClubQuincy/Netrunner |
| Graphic Image | None |
| Display in Larger Works | Required |

### What you must do with NetRunner's original files

- **Keep the notices.** Do not remove or alter copyright notices, LICENSE, LICENSES/, NOTICE or the attribution. Distribute source of covered files under CPAL-1.0 and say where you changed them.
- **Show the attribution when your application launches.** If your application includes any CPAL-covered NetRunner file and has a graphical interface, it must display the Attribution Information prominently when it is launched or a session starts, for long enough to give reasonable notice. NetRunner shows it on the lock screen, which appears at every launch and every return from the background, and NetRunner Desktop shows it in a status line that is visible from launch.
- **Give no less prominence than other credits.** If your application credits anyone else, NetRunner's attribution must be at least as prominent.
- **Larger Works are included.** A program that combines NetRunner's CPAL files with other code must still display the attribution. Only the CPAL files must stay under CPAL-1.0; your other code keeps its own license.
- **Network use counts as distribution.** If you make a modified version available for others to use, including over a network, you must make the source of your modifications to CPAL-covered files available under CPAL-1.0 (sections 3.1, 3.2 and 15).

### What you must do with PhoneClaw's files

Follow Apache-2.0: keep its license and copyright notices, mark files you change, and include the license with any redistribution. Apache-2.0 does not require any on-screen credit. NetRunner nevertheless credits PhoneClaw on its launch screen, directly beneath its own credit.

## Contributions

New files you add are NetRunner original work and must be listed in `Docs/licensing/cpal-paths.txt` (CI will remind you). They are contributed under CPAL-1.0. Changes to PhoneClaw files are contributed under Apache-2.0. Contribute only work you are entitled to license this way.

## Related project

[ARC](https://github.com/CoinClubQuincy/Augmented-Runtime-Command-Control-Server), the server NetRunner can connect to, is CPAL-1.0 with the attribution "ARC — Originally developed by R. Quincy Jones." NetRunner talks to ARC over its network API and includes none of ARC's code.
