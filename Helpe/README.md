# Helpe

A minimal SwiftUI placeholder app used by the IPA packaging pipeline. Replace the files in `Sources/` with your own app code to package your app instead.

## Build Locally

1. Install [XcodeGen](https://github.com/yonaskolb/XcodeGen).
2. Run `./build_ipa.sh` on macOS with Xcode installed.
3. Open the generated `Helpe.ipa`.

## Package With GitHub Actions

Run the **Build Unsigned IPA** workflow. The workflow creates `Helpe.ipa` and uploads it as an artifact. The app is unsigned, so it is intended for tools that accept unsigned or pseudo-signed IPAs. Installing on a standard iPhone still requires Apple development signing.
