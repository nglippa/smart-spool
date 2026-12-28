# Publishing an update

Installed copies of SmartSpool look for new versions in `appcast.xml` on GitHub's `main` branch. Nothing
reaches anyone until that file is on `main`.

**There is one channel.** Whatever `appcast.xml` lists is offered to every installed copy. GitHub's
"pre-release" tick has no effect on it, so do not list a build there that the beta user should not get.

## Each release

1. In `project.yml`, raise `MARKETING_VERSION` as needed and **always raise `CURRENT_PROJECT_VERSION`**: the
   build number is what decides whether a version is newer.
2. Add the changes to [RELEASE_NOTES.md](RELEASE_NOTES.md), and commit.
3. `scripts/release.sh`
4. `RELEASE_TAG=v1.2.0-beta.1 scripts/appcast.sh dist/SmartSpool-1.2.0-unsigned-dev.dmg`
   If macOS asks to let `generate_appcast` use the signing key, choose **Always Allow**.
5. `scripts/verify-release.sh dist/SmartSpool-1.2.0-unsigned-dev.dmg appcast.xml v1.2.0-beta.1`
   Every line must say PASS.
6. Create the GitHub release with that tag and attach **the same** disk image. Rebuilding it after step 4
   breaks the signature.
7. Commit `appcast.xml` and push it to `main`. Do this last: it is what reaches installed copies.

To withdraw a release, take its entry out of `appcast.xml`. Copies that already installed it stay on it; fix
the problem with a higher build number.

## The signing key

The private key is in the login keychain of the Mac that releases, under the account `smartspool`. Only its
public half is in the app. **If it is lost, installed copies can never be updated again** and everyone has to
download a new one by hand.

In Terminal, keep an encrypted copy outside the repository, on a USB stick or in a password manager:

```sh
scripts/signing-key.sh backup ~/Desktop/smartspool-update-key.enc   # asks for a passphrase of 12+ characters
scripts/signing-key.sh verify ~/Desktop/smartspool-update-key.enc   # must print OK
scripts/signing-key.sh restore <file>                               # on a new Mac
```

The copy is useless without the passphrase, so keep the passphrase somewhere else.

## First release with in-app updates

Rehearse delivery from GitHub before the beta user relies on it. Their copy reads only `appcast.xml` on
`main`, so nothing in steps 1 to 4 can reach it. Each step that puts something on GitHub needs the owner's
approval. A draft release is no help: installed copies cannot download from a draft.

1. **Before anything public:** back up the signing key and verify the copy (below). Run
   `scripts/test.sh --gui`, then `scripts/test-update-ui.sh prepare` and `run`.
2. Push the branch (not `main`). Publish pre-release `v1.2.0-beta.1` with the image, its `.sha256` file and
   the signature already made for it (`dist/appcast-v1.2.0-beta.1.xml`). Do not rebuild the image.
3. Build a test-only 1.2.1 (build 5) into its own `OUTPUT_DIR`, publish it as pre-release `v1.2.1-test.1`,
   and commit its feed as `appcast.xml` on a branch `update-staging`. The next real release must then be
   build 6 or higher.
4. On a second Mac, or a separate macOS user account with no SmartSpool data: download 1.2.0 with Safari,
   **Open Anyway**, drag it to Applications and enter a spool. Then
   `defaults write dev.lippalabs.smartspool SUFeedURL https://raw.githubusercontent.com/nglippa/smart-spool/update-staging/appcast.xml`,
   reopen, and use **Check for Updates… ▸ Install Update**. It must relaunch as 1.2.1 (5), with the spool
   intact and no second Gatekeeper prompt. Afterwards `defaults delete dev.lippalabs.smartspool SUFeedURL`,
   and delete the test pre-release and the staging branch.
5. Publish: merge to `main` with `appcast.xml` listing 1.2.0 only. Then download the image and `.sha256` from
   the release and `appcast.xml` from `main` (GitHub may serve the old one for a few minutes), and run
   `scripts/verify-release.sh` on the downloads.
6. On the beta user's Mac: in the old version, **Settings ▸ Export Everything**; quit; download 1.2.0,
   replace the app in Applications, **Open Anyway**, and compare a few spools. This is the last download by
   hand: the version they have now cannot update itself.
7. Rehearse the first real update through `update-staging` as in step 4 before listing it on `main`.
