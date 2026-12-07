# Validation and device acceptance

Automated checks were run on macOS 27.2.1 using Xcode 27.2 / Swift 6.4.2. Results below distinguish compiled targets from interactive device testing.

| Check | Result |
| --- | --- |
| Swift Testing client suite | Passing; 9 tests, including clearing every cache namespace and cancelling in-flight requests |
| Swift Testing server suite | Passing; 13 tests, including user removal with related-data cleanup and preservation of other members |
| HTTPS sent to the HTTP listener, followed by corrected registration with the same key | Passing; TLS error is explained and no account is created until the corrected request succeeds |
| HTTP hostnames and IP addresses in registration and account-key import | Passing |
| Explicit server bind address, CLI host argument, and missing-port connection errors | Passing |
| Server URL independent of credentials and challenge signatures | Passing; separate URL settings persist, exports and challenges omit the URL, and an existing account reconnects through another address with a fresh session |
| Real HTTP registration, upload, create, feed, image retrieval, second-device identity authentication | Passing through URLSession against the NIO server |
| Automatic client reauthentication after server restart | Passing |
| Separate server process: graceful SIGTERM, exclusive maintenance lock, backup, restored disk store, CLI key reset, old key rejection, CLI user removal | Passing |
| Disk feed cache reopen, 128-post pruning, account/server separation, image LRU eviction | Passing |
| Xcode Social scheme, generic iOS Simulator | Build passes |
| Xcode Social scheme, My Mac (Designed for iPad) | Build passes |
| Xcode SocialServer scheme, macOS | Build passes |
| Interactive iPhone/iPad runtime | Pending: installed simulator runtime is iOS 26.5, below the required iOS 27 |
| Interactive Mac client runtime, physical-device Keychain, Universal Clipboard, Tailscale sharing | Pending: requires device signing and configured private server |

Open `Social.xcodeproj` to build in Xcode. Run `Scripts/check.sh` to repeat automated tests and iOS, Mac client, and server builds. Tests create temporary stores and subprocesses, use random loopback ports, and remove their temporary files. They do not use personal accounts or change Tailscale settings. The process-level test expects the server binary produced by `swift test` in `.build/debug` or `.build/out/Products/Debug`.

Before sharing with friends, run this acceptance sequence on an iOS 27 iPhone, an iPadOS 27 iPad, and the same iPad app on an Apple silicon Mac:

1. Configure signing in Xcode and run Social on each device. Confirm the app initially offers `http://100.120.253.83:8080` and the server uses `100.120.253.83:8080` without options; set and save a different reachable address if needed. For direct Tailscale access, bind using `--host SERVER_TAILSCALE_IP` and use `http://SERVER_TAILSCALE_IP:8080` in the client. Alternatively, forward through Tailscale Serve on port 80.
2. Register two test accounts. Confirm a key is retained when connectivity is interrupted during registration, then retry. For local testing, start the server with `--host 127.0.0.1`, try `https://127.0.0.1:8080`, confirm the TLS explanation, correct and save Server URL as `http://127.0.0.1:8080`, and retry with the same saved key. Attempt a duplicate username and choose another username. Verify usernames remain lowercase and immutable after registration.
3. Search People, follow/unfollow, inspect counts and profile grids, and confirm the feed includes self and following only. Tap each already selected Feed, People, and Profile tab to reload its content; confirm People keeps the current search query and Profile updates its counts and posts. Confirm tapping a different tab still selects it, dragging down shows no pull-to-refresh control, repeated reload taps do not duplicate posts, and New post still opens the composer over the current tab. Scroll across at least two pages. Confirm other authenticated members' posts remain visible on their profiles.
4. Publish from Photos and Files with and without a caption. Include an EXIF-rotated photo, a very wide image, and a tall image. Confirm aspect ratio, normalized orientation, metadata removal, thumbnails, vertical scrolling, and pinch/double-tap zoom. Try malformed and oversized image files.
5. Interrupt publishing after upload and after post submission. Close and reopen the app; retry the saved draft and confirm a single post appears. When submission is ambiguous, keep the frozen request until the server confirms the result.
6. Toggle likes and follows while disconnecting the network; failed optimistic state should revert. Confirm failed compositions remain available for manual retry. Reconnect and confirm writes succeed. Delete your own post and confirm another account cannot delete it.
7. Load feed images, quit, disconnect Tailscale, then launch fresh. Cached posts should appear immediately with an offline indication. Viewed images remain available; uncached images show placeholders. Reconnect and foreground the app to refresh. Test cache limits with more than 128 posts and 512 MiB of viewed images.
8. Copy the account key and paste/import it on another device using Universal Clipboard. Confirm the clipboard item expires after two minutes. Try a malformed key, an incorrect key, and a mismatched account ID; the working identity must remain active. Switch server/account and confirm no cached content appears from the previous namespace.
9. Keep the app open across a one-hour session expiry and a server restart. Both should reauthenticate automatically. Confirm a server backup restores posts and images, then use the administrator's CLI key reset and import the replacement account key. The replacement key must work and the old key must fail. Confirm the Account and welcome screens offer the recovery email link to `poed@me.com` instead of key-generation controls.
10. From a friend's Tailscale account, verify HTTP access to 8080 for a direct listener, or 80 for Tailscale Serve, and blocked access to SSH/other ports. Verify the backend uses the configured interface; a proxy-only setup should remain loopback-only. Sleep the host to confirm the documented availability limitation.
11. Save a test account's key outside the app, populate caches and drafts for multiple imported accounts, and disconnect the network. In Account, cancel Remove account once and confirm the account remains. Confirm removal and verify the welcome screen appears, stays signed out after relaunch, and no older cached posts, images, drafts, or recovery keys remain. Import the saved key after reconnecting and confirm the server account and posts are intact. Repeat removal while a feed or image request is in flight.
12. While signed in, change and save Account → Server URL between local and Tailscale/proxy addresses for the same server. Confirm the username and exported key stay unchanged, old requests do not update the new feed, and feed refresh, publishing, and image loads use the new address. Relaunch to check that the address persists. Save an unreachable address while offline, then correct it without removing the account. Configure the destination URL separately when importing a key on a second device.

Do not treat the passing builds as evidence that the interactive acceptance sequence has been completed.
