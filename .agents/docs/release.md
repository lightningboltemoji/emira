# Builds and release

- `make build` and `make test` are the loop. `make app` assembles `dist/emira.app`, `make dist` adds the archive, and `make install` copies the app to `/Applications`, where the login item expects it.
- **macOS 26 and arm64 only**, with no `@available` checks or legacy paths. Warnings are errors in every target.
- **Grants survive a rebuild only if the signature does.** TCC records a grant against the code signature, so builds are signed with the self-signed `emira` certificate when it's in the login keychain; ad hoc, the fallback, loses Accessibility and Screen Recording every time. CI signs with the same certificate; its p12 is backed up outside the repo, and a new certificate makes every user grant again. The nested CLI is signed before the bundle, which seals it.
- `Resources/Info.plist` sets `LSUIElement` and a stable `CFBundleIdentifier`.
- **The git tag is the only version.** No file carries a number: `make app` stamps `git describe` into the bundle's copy of `Info.plist`, the source says `0.0.0`, and a binary run from `.build` says `dev`.
- **Two channels.** A push to `main` updates the `tip` prerelease, under a fixed asset name so its URL is a permalink. A `v*` tag, pushed by a person, publishes that version once and bumps the Homebrew cask; `tip` has no cask, since its asset is replaced in place. `ci.yml` builds and tests pull requests; `release.yml` tests before it publishes.
- Archives are `ditto -c -k --keepParent`, never `zip`, which mangles symlinks, extended attributes and the signature.
- The icon is `Resources/emira.icon`, compiled by `actool`, which comes with Xcode; without it the bundle builds with no icon.
