# ESP_codev + ACE bypass (merged)

Single injected dylib: KrythonZ / CodeV ESP UI + ACE (TssSdk) client-side bypass.

## Layout

```
ESP_ACE/
├── Tweak_UI_ESP.mm      # ESP / ImGui overlay (unchanged)
├── EspCore.h
├── DobbyShim.h
├── ace/
│   ├── common.h / common.m
│   ├── env_hook.m       # jailbreak / anti-debug / dyld hide
│   ├── ace_hook.m       # tss_sdk_* exports
│   ├── ui_hook.m        # ACE popups + isCaptured
│   └── entry.m          # constructor → env → UI → poll ACE
├── Makefile             # Theos, links ACE .m + Dobby
└── .github/workflows/build.yml
```

## Load order

1. `ace/entry.m` constructor installs env hooks immediately, UI swizzles on main, then polls for ACE symbols and arms `ace_hook`.
2. `Tweak_UI_ESP.mm` constructor starts the Metal overlay after ~3s (unchanged).

Both live in one dylib (`ESP_codev.dylib`). Image-name hide list includes `ESP_codev`, `acebypass`, Dobby, Substrate, Frida, Flex, etc.

## Build (GitHub Actions)

Push this folder as the repo root (workflow must sit at `.github/workflows/build.yml`).  
Actions → run workflow → artifact **ESP_codev_ACE** → `ESP_codev.dylib`.

## esign

1. Inject `ESP_codev.dylib` into `Payload/Game.app/Frameworks/`.
2. Entitlements: enable **get-task-allow** (and platform-application if you use it). Dobby needs writable code pages.
3. Optional: rename dylib to a bland system-style name; keep `ESP_codev` / `acebypass` substrings out of the final filename if you want extra margin from string scans (hide list already covers the default names).

## Notes

- ACE packet path (`encrypt` / `decrypt` / `ioctl` / `setuserinfo*`) is **passthrough** — do not drop packets or server risk score climbs.
- `_tss_sdk_ischeatpacket` → 0, `tss_unity_is_enable` → 0.
- ACE forces `UIScreen.isCaptured` / `UIWindow.isCaptured` to NO so the client screenshot path stays quiet. ESP still uses the secure `UITextField` canvas for overlay isolation.
- Debug ACE logs: set `g_ace_verbose = 1` in `ace/common.m`, rebuild, filter syslog for `[acebypass]`.
