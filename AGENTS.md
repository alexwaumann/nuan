# Working in this repo

Nuan is an iPhone app. Everything lives under `ios/`; see `README.md` for the layout, build and
test commands. One person owns the repo, builds happen on their Mac, and there is no CI.

## Getting changes into `main`

- `main` is linear. Merge with fast-forward only: rebase your branch onto `main`, then
  fast-forward `main` to it. Never create a merge commit. The owner's clone sets `merge.ff only`
  and `pull.ff only`, so a non-fast-forward merge fails; fix it by rebasing, not by overriding the
  setting.
- Work in a branch or worktree as usual; it goes back into `main` by fast-forward.
- Skip pull requests by default. The commit message is the record of a change, so write it to
  stand on its own. Open a PR only when the owner asks for one or a change needs a write-up or
  screenshots, and merge it with "Rebase and merge".
- Releases are cut from the owner's machine and marked with a tag (`v1.0`, `v1.1`, ...). Tag only
  when the owner asks for a release.

## When to merge

- If the owner has already agreed to the change (for example they saw the mockups and said to
  merge when done), run the tests, then fast-forward `main` and push without asking again.
- If the change includes something only the owner can check on a real phone (share sheet
  behaviour, other apps, background work, audio, anything the simulator can't show), do not merge
  yet. Install the build on their phone with `ios/scripts/phone.sh`, tell them exactly what to try,
  and wait for their answer. Merge and push once they confirm it works.
- When unsure which case applies, treat it as the second.

## Checks before merging

- `ios/scripts/test.sh mac` for the package tests (`sim` for the simulator run).
- The app builds for the simulator (scheme `Nuan`, project `ios/Nuan.xcodeproj`).
- Never commit `ios/Config/Local.xcconfig`, `.env` files or API keys. The repo is public.
