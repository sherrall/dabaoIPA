# Helpe IPA

This repository contains a minimal placeholder iOS app and a GitHub Actions workflow that packages it into an unsigned IPA. It works as an IPA packaging template: replace the files in `Helpe/Sources/` with your own app code, then run the workflow.

## Build

1. Go to the Actions tab.
2. Run **Build Unsigned IPA**.
3. Download the `Helpe-unsigned-ipa` artifact.

The app is unsigned, so the IPA is intended for tools that accept unsigned or pseudo-signed IPAs. Installing on a standard iPhone still requires Apple development signing.
