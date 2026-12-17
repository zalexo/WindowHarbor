# Isolated Sparkle installation proof

Run on macOS after the pinned Sparkle artifact has been downloaded:

```sh
./scripts/check-sparkle-update.sh
```

The script compiles a separate AppKit executable, stages two toy bundles with versions
1 and 2, generates an ephemeral CryptoKit Ed25519 key, signs the version-2 ZIP, and
serves it from a temporary loopback HTTP server. The custom user driver accepts both
download and installation without presenting windows. Both hosts use ad-hoc hardened
runtime signing and the existing Debug Library Validation entitlement; upstream
framework/helper signatures are preserved.

Version 1 delays termination through `NSTerminateLater` and asynchronously calls
`replyToApplicationShouldTerminate:YES` after 200 ms. The check succeeds only after
the installed bundle has version 2, the event order confirms the delay preceded
relaunch, and the installed code passes deep/strict signature verification.

This does not launch WindowHarbor, access its profile or AX registry, use its signing
key, publish a feed, or test its actual shutdown logic. The two fixtures share a unique
random probe identifier. Temporary files and that exact identifier's test cache and
preferences are removed afterward. The toy app has a 120-second failure deadline;
the outer observer has a 150-second deadline.

This proves local ad-hoc Sparkle install/relaunch mechanics with an ephemeral archive
signature. It does not prove Gatekeeper behavior for a browser-downloaded bootstrap,
Developer ID/notarization, other macOS versions, distribution hosting, or the real
WindowHarbor A → B/profile/Accessibility acceptance.
