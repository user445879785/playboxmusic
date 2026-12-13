# Playbox Music: project memory

## Push to main yourself, always (the user, 2026-12-13)
"Always push to main, don't wait for my approval." When a change is done, merge it into `main`
and push right away (fast-forward or merge commit). Never stop to ask for approval to merge or push.
A push to `main` builds the IPA and publishes the `music-current` release.

## Building
- iOS app (SwiftUI, XcodeGen `project.yml`); no Xcode in cloud sessions, so the GitHub Actions
  workflow (`.github/workflows/build-music-ipa.yml`, macOS runner) is the only compiler.
- Since 2026-11-29 every run fails in seconds: "The job was not started because your account is
  locked due to a billing issue." Until the user fixes GitHub billing, nothing gets built; re-run
  the workflow (workflow_dispatch) once it's fixed.

## Notes
- Liquid Glass (`.glassEffect`) keeps the place and tint it was first drawn with: don't put
  anything that moves or changes colour (selection bubble, accent) in a glass tint (2026-12-13).
- App icon: `PlayboxMusic/Assets.xcassets/AppIcon.appiconset/AppIcon.png` (1024, no alpha).
