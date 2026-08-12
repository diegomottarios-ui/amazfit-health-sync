# AmazfitHealthSync -- cloud-built version

Same app as `../ios-app/` (pulls HRV + body temperature from the homelab
Amazfit bridge and writes them into Apple Health), but built via GitHub
Actions instead of a local Xcode install -- set up 2026-08-12 after this
Mac's own Xcode install proved unreliable due to a confirmed hardware
fault (see the `mac_hardware_reliability_2026_08_12` memory note: Apple
Diagnostics returned PPM002, a RAM issue, and repeated SHA-256 hashes of
the same static file came back different across runs -- retrying a
7.7GB local extraction on this hardware isn't worth it).

## How this works

1. **`project.yml`** is an [XcodeGen](https://github.com/yonaskolb/XcodeGen)
   spec -- GitHub's macOS runner generates a real `.xcodeproj` from it at
   build time, so no hand-crafted/fragile `.pbxproj` file needs to live in
   this repo.
2. **`.github/workflows/build.yml`** runs on every push to `main` (or can
   be triggered manually from the Actions tab): installs xcodegen,
   generates the project, and runs `xcodebuild` with
   `CODE_SIGNING_ALLOWED=NO` -- an *unsigned* build. Signing intentionally
   does not happen here.
3. The workflow uploads the result as a build artifact named
   `AmazfitHealthSync-ipa` -- download it from the workflow run's page
   (Actions tab -> the run -> Artifacts section at the bottom).

## Installing it on your iPhone (this is where signing happens)

Since the build is unsigned, you sideload+sign it locally with
[AltStore](https://altstore.io) using your free Apple ID -- same
mechanism Xcode's "Automatically manage signing" would have used, just
via a much lighter tool (~15MB, not a multi-GB Xcode install):

1. Install **AltServer** on any Mac or Windows PC (does not need to be
   this homelab Mac -- pick whichever machine is most convenient/reliable).
2. Run AltServer, use its menu to install **AltStore** onto your iPhone
   over USB/WiFi (first time only). Sign in with your Apple ID when
   prompted -- this is the same free-account flow as before, same
   limitations (app expires ~7 days, needs re-signing -- AltStore
   automates this if AltServer is running periodically on the same WiFi).
3. Download `AmazfitHealthSync.ipa` from the latest successful GitHub
   Actions run (any device/browser -- doesn't need to be near the iPhone).
4. AirDrop or transfer the `.ipa` to the iPhone, open it with AltStore
   (Share -> AltStore, or import from Files within the AltStore app) --
   this triggers AltStore to sign it with your free Apple ID and install
   it, same as Xcode would have.
5. Trust the developer profile if prompted: Settings -> General -> VPN &
   Device Management.
6. Open the app, grant Health permissions (make sure both HRV and Body
   Temperature toggles are on), tap **Sync Now**.

## Making code changes later

Edit the files in `Sources/`, commit, push to `main` -- the workflow
rebuilds automatically. Download the new `.ipa` and re-sideload via
AltStore the same way.
