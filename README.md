# Social

A small private social network for iOS/iPadOS 27 and Apple silicon Macs running macOS 27. The SwiftUI iPad app runs directly on Mac. A macOS executable hosts the API and a versioned SwiftData store. Registration is open to anyone who can reach the server, up to 100 accounts.

## Build and run

Requirements: Xcode 27.2 (Swift 6.4) and macOS 27. Tailscale is used when sharing the server with other devices. There is one direct external dependency: **SwiftNIO, pinned to 2.105.0**. SwiftPM resolves its Apple dependencies; `Package.resolved` pins those too. The client and shared API module use Apple frameworks only.

Open `Social.xcodeproj`. The **Social** scheme builds the iPhone/iPad app; **SocialServer** builds the Mac command-line tool. Select your development team and a unique bundle identifier for physical devices. Select **My Mac (Designed for iPad)** to run the same client on an Apple silicon Mac. Server launch arguments are configured under Product → Scheme → Edit Scheme → Run → Arguments.

For command-line server development:

```sh
swift build
swift run social-server
```

With no arguments, the server listens on **100.120.253.83:8080**, stores data in **~/Library/Application Support/SocialServer**, and accepts uploads up to **64 MiB**. The app defaults to **http://100.120.253.83:8080** unless a different address has been saved. Running the SocialServer scheme in Xcode uses the same defaults. `serve` is optional; override individual settings with `--data`, `--host`, `--port`, or `--upload-mib`. For example, `swift run social-server --data "$PWD/.local-data" --host 127.0.0.1 --port 8081` uses a separate development store and port. Use `social-server --help` to display usage without starting the server. The `backup` and `reset-key` commands require an explicit `--data` path; `remove-user` also supports the default store.

For loopback testing in the iOS simulator, start the server with `--host 127.0.0.1` and use `http://127.0.0.1:8080` in the app. HTTP is enabled for both local and remote server addresses. Other devices can connect directly to the Mac’s Tailscale IP on port 8080, or through Tailscale Serve below. HTTPS addresses remain supported when configured. Usernames are immutable and contain 3–30 lowercase ASCII letters, digits, or underscores. The client saves the signing key in non-synchronizing, device-only Keychain storage **before** registering. Preserve the app installation or copy its account key before deleting it.

If registration reports a TLS error, check the scheme and port. The backend on port 8080 speaks HTTP. For the default server, use `http://100.120.253.83:8080`. For a server explicitly bound to loopback, use `http://127.0.0.1:8080`; HTTPS to the HTTP port fails during the TLS handshake. On another device, use the Mac’s Tailscale IP with port 8080 when binding directly, or the address exposed by Tailscale Serve. Set the address in the welcome screen’s **Server** section and choose **Save server URL** before creating or importing an account. After a failed registration, correct and save the address there, then choose **Retry registration**. The app preserves the saved signing key when correcting this address. There is no need to delete the app or its Keychain item.

## HTTP and sharing

For direct HTTP over Tailscale, bind the backend to the Mac’s Tailscale IP. Replace the example IP with the server Mac’s address, and keep the existing data directory:

```sh
swift run social-server serve --data "$HOME/Library/Application Support/SocialServer" --host 100.101.102.103 --port 8080
```

Enter **`http://100.101.102.103:8080`** in the client and allow TCP 8080 in the tailnet policy for the intended members. `--host` controls the listening address and `--port` controls its port. An HTTP URL without a port uses port 80. For direct access, the client URL must include `:8080`. Use `--host 0.0.0.0` to listen on all IPv4 interfaces when needed.

Alternatively, bind to loopback explicitly and forward HTTP port 80 with Tailscale Serve:

```sh
tailscale serve --bg --http=80 http://127.0.0.1:8080
tailscale serve status
swift run -c release social-server serve --data "$HOME/Library/Application Support/SocialServer" --host 127.0.0.1
```

Use the exact HTTP origin printed by `tailscale serve status`. The app currently allows HTTP through its App Transport Security configuration (`NSAllowsArbitraryLoads`). The server URL is a client connection setting, independent of usernames and signing keys. Clients may use different reachable addresses for the same server. The backend defaults to **100.120.253.83:8080**; `--host` and `--port` can change this. It trusts no identity headers from the proxy. The Mac must stay awake and connected for friends to access it. Tailscale Serve is private to the tailnet; do not enable Funnel.

Share the server machine with friends using Tailscale machine sharing, or invite them into your tailnet. Each client must accept the share and connect Tailscale. Replace any permissive/default allow-all access policy with narrowly scoped grants. For example, merge this into your tailnet policy using the actual identities and machine address:

```json
{
  "groups": { "group:social-friends": ["friend@example.com"] },
  "hosts": { "social-server": "100.100.100.100" },
  "grants": [{
    "src": ["group:social-friends", "autogroup:shared"],
    "dst": ["social-server"],
    "ip": ["tcp:80"]
  }]
}
```

This example grants the Tailscale Serve port, **80**. For a direct listener on the Mac’s Tailscale IP, grant **8080** instead. With Tailscale Serve, keep port 8080 loopback-only. Do not retain broader grants that also give friends SSH or access to other services on the host. Test policy changes using Tailscale's access-policy tests and a friend's device; policies are additive. See [Tailscale Serve HTTP setup](https://tailscale.com/docs/reference/tailscale-cli/serve#use-https-and-http-servers), [machine sharing](https://tailscale.com/docs/features/sharing), and [grants](https://tailscale.com/docs/reference/syntax/grants).

## Accounts and recovery

Account → **Copy account key** exports a versioned text credential containing the username, account ID, and Ed25519 private key. The server address is saved separately on each device. The user-initiated copy allows Universal Clipboard and expires after two minutes. On the other device set and save its server URL, then choose **Import account key** and Paste. Import signs in and checks the account ID before replacing the local credential. Private keys never go to the server.

The app signs one-use 60-second challenges for registration and login. Challenges bind operation, username, public key, nonce, challenge ID, and expiry with a domain-separated deterministic encoding. Bearer tokens are random, in-memory, and last one hour. The client renews automatically and reauthenticates after server restarts. Session logout is available through the API. There is no password or email recovery.

Account → **Server** → **Save server URL** changes the address at any time without replacing the username or signing key. The app cancels requests to the old address, discards its session token, and reconnects using the same account. Address changes are saved even when offline. Cached content and drafts remain scoped to their server address and account.

Account → **Remove account** clears the server setting, all saved account keys (including any older recovery key), drafts, cached posts, images, and session credentials from this device, then returns to the welcome screen. Removal works offline and leaves the server account and its content intact. Copy and save the account key before removing it if you want to sign in again.

For help recovering an account, email [poed@me.com](mailto:poed@me.com). The Account and welcome screens include this contact link.

An administrator can still replace a verified member's public key using the command-line tool. Stop the server, then:

```sh
social-server reset-key --data /path/to/SocialData --username alice --public-key BASE64_PUBLIC_KEY
```

Restart the server and import the corresponding replacement account key. Posts, follows, likes, and account ID are preserved. Stopping the server also revokes all old sessions. An old stolen private key no longer authenticates.

## Images, offline reading, and retries

Choose one image through Photos or Files. The app normalizes orientation, strips metadata, and encodes a JPEG fitted within 4096 × 16384 pixels without upscaling. The server independently verifies and re-encodes JPEGs, creates a thumbnail with longest edge at most 512, and serializes image processing. Uploads default to 64 MiB (`--upload-mib 1` through `64` can lower it). Original source files and their metadata are not stored by the server.

An authenticated upload returns an owner-bound ID valid for one hour. Publishing consumes it only after both image files exist. A client-generated post ID and a frozen request make response-loss retries idempotent. A failed draft remains on disk; reopen New post and retry. After an ambiguous publish response the draft's image and caption are locked until publication is resolved. Pending uploads expire; startup and five-minute cleanup remove expired, interrupted, and orphaned image files.

Feed includes your own posts and followed members, newest first. Other members' profiles and posts are visible to all authenticated members. Likes and follows are idempotent, update optimistically, and roll back on failure. Only an author can delete a post. Captions allow 2,200 characters.

The separate client SwiftData cache holds up to **128 feed posts per server/account**, shown before network refresh. Viewed images use a disk LRU cache capped at **512 MiB total**, with keys scoped to server/account. Uncached images show a placeholder offline. Profile pages and the directory require connectivity. The app refreshes on foreground entry. Tap the already selected Feed, People, or Profile tab to reload its content; People keeps the current search query. Feeds and profiles paginate while scrolling. Tap a photo for a zoomable viewer; tall images scroll vertically. Rendering downsamples images to limit memory use.

## Operations, backups, and restoration

To permanently remove an account by its exact username, stop the server and run:

```sh
social-server remove-user --username alice
```

This uses the default data directory, `~/Library/Application Support/SocialServer`. Add `--data /path/to/SocialData` for another store. The command removes the account and public key, all its posts and image files, pending uploads, likes, and follows in both directions. Other members' content remains. The removed username can be registered again. The command fails if the store is in use, the username is invalid, or the member does not exist. Restart the server afterward.

`social-server --help` lists the available commands. The data directory has an exclusive `flock`; a second server or maintenance command fails while it is in use. SIGINT/SIGTERM stop new work, drain active requests, and shut down NIO. JSON request bodies are limited to 16 KiB, headers to 8 KiB, uploads to the configured cap; requests have idle and total deadlines, with bounded concurrent buffering. The API returns JSON errors and does not log credentials or request bodies.

For unattended operation, build Release, copy the executable to a stable location, and adapt `Config/org.example.social-server.plist`. Replace every `/ABSOLUTE/PATH`, save it in `~/Library/LaunchAgents/`, then:

```sh
launchctl bootstrap "gui/$(id -u)" "$HOME/Library/LaunchAgents/org.example.social-server.plist"
launchctl kickstart -k "gui/$(id -u)/org.example.social-server"
```

Before maintenance, unload the LaunchAgent so KeepAlive cannot restart it:

```sh
launchctl bootout "gui/$(id -u)" "$HOME/Library/LaunchAgents/org.example.social-server.plist"
social-server backup --data /path/to/SocialData --to /path/to/new-backup-directory
```

Backup copies the complete stopped store, including SQLite WAL/SHM sidecars and image files, through a temporary directory, then atomically renames it. The destination must be new and outside the data directory. Backups contain member content and public keys; protect them like the original data.

To restore, stop/unload the server, rename the current data directory as a rollback copy, copy the **entire** backup into its place, set permissions so only the server user can access it (`chmod -R go-rwx /path/to/SocialData`), and restart the server. Do not cherry-pick only `Social.store`; WAL files can contain committed changes. Verify sign-in, a full image, and a thumbnail before deleting the rollback copy. Client signing keys are stored on devices and are not part of server backups.

## Validation

Run `Scripts/check.sh` to execute Swift Testing suites and compile both Xcode schemes. Test coverage includes challenge tampering/expiry/replay, session expiration/restart, recovery, authorization, duplicate mutations, lost-response post retries, tied timestamp pagination, image orientation/bounds/metadata/malformed inputs, upload cleanup, real disk reopening and restoration, exclusive locks, HTTP JSON errors and body limits, key export parsing, cache pruning, eviction, and account separation.

`docs/DEVICE-TESTING.md` records automated checks and the remaining physical-device acceptance steps. This repository does not install a LaunchAgent, change Tailscale policy, publish a service, or use your personal accounts automatically.

The project uses the same folder synchronization as PG and Paint. Add Swift files anywhere under `Social/` and Xcode includes them in the app automatically. No project generation is required. The `SocialServer` target tracks `Server/Sources/SocialServer/` the same way.

App files are organized into `Social/Model`, `Social/View`, and `Social/Utility`, with one view per file. `Social/Utility/Colors.swift` defines opaque sRGB integer literals in `0xRRGGBB` form and the shared palette. Client services remain in `Client/Core`, shared API types in `Shared`, and server code in `Server`. Swift files use tabs and one statement per line; `.swift-format` records the formatting settings.
