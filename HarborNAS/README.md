# Harbor for iPhone — experimental source

This SwiftUI project connects to Harbor NAS over HTTPS and supports status, the fixed app catalogue, install/start/stop/remove, and opening the installed app's web page. It is source code, **not** a signed IPA; it has not been compiled or tested on iOS in this environment.

## Build on a Mac

1. Install Xcode and XcodeGen (`brew install xcodegen`).
2. In this directory run `xcodegen generate`, then open `HarborNAS.xcodeproj` in Xcode.
3. In Signing & Capabilities choose your Apple Development team and change the bundle identifier to a unique identifier belonging to you. Select an iPhone or simulator and build/run. A physical phone must be connected or paired, trust the Mac, and use the appropriate Apple signing provisioning. Distribution/TestFlight requires the appropriate Apple Developer account setup.
4. On the NAS run `harbor-nas-fingerprint` and copy its SHA-256 fingerprint. Connect the phone to the same LAN (or a secured VPN). Enter the server URL `https://<NAS-IP>:8443`, the fingerprint, and the Harbor dashboard password set with `sudo harbor-nas-password`. The app checks the exact certificate against the supplied fingerprint before sending the password. Check it using a trusted console rather than accepting a fingerprint from a network prompt.

The URL and certificate fingerprint are retained in iOS preferences; the password is not saved and session tokens are held only in memory. Sessions expire after eight hours or a server restart; sign out and reconnect. When the server certificate changes, verify the new fingerprint out-of-band and enter it again. Apple's Local Network access prompt may appear.

Third-party apps are opened separately on their own HTTP ports. They are not protected by the Harbor certificate; configure HTTPS for sensitive services. File browsing, notifications, remote access provisioning, background sync, and App Store distribution are not implemented. Do not expose the NAS to the public internet.
