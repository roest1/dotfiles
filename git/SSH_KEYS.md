# SSH keys: auth and signing

Setting up a repo on GitHub is in
[roest1/.github](https://github.com/roest1/.github/blob/main/GITHUB_SETUP.md).

One key per machine. Git authenticates to GitHub with it, so no token is stored
for git. `gh` keeps its own login, separate from git's.

On a new machine `bootstrap.sh` does this itself when `~/.config/dotfiles/plugins`
names a GitHub repo over SSH: `gh auth login -h github.com -p ssh` generates the key and
uploads it. By hand it is:

```bash
ssh-keygen -t ed25519 -C "<user>@<machine>"
gh auth refresh -h github.com -s admin:public_key     # the scope that lets gh upload a key
gh ssh-key add ~/.ssh/id_ed25519.pub --title "<machine>"
ssh -T git@github.com                                 # expect: Hi <user>!
gh config set -h github.com git_protocol ssh
```

- **gh's token keeps `admin:public_key`**, on purpose since 2026-11-25. `github`
  ([roest1/github-tui](https://github.com/roest1/github-tui)) is to manage the account's
  SSH keys, and without the scope it would have to send you to a browser each time. The
  cost is what the scope is: a token that can add a login key to the account, sitting in
  this machine's keyring. To hand it back:
  `gh auth refresh -h github.com -r admin:public_key`.

- **Answer No when gh asks "Authenticate Git with your GitHub credentials?"**
  `gh auth login` and `gh auth refresh` both ask. Yes runs `gh auth setup-git`,
  which writes a credential helper into `~/.gitconfig`, a tracked file in
  `dotfiles`. It also sets this host's `git_protocol` back to `https`.
- **Set `git_protocol` with `-h github.com`.** The per-host value overrides the
  global one, so a plain `gh config set git_protocol ssh` can read `ssh` while
  `gh auth status` still says `https`.
- **No credential helper in `git/gitconfig`.** Its `insteadOf` rules send only
  your own owners' repos over SSH, so public clones still work on a machine with
  no key. See the comments in [`gitconfig`](gitconfig). CI rejects a credential
  helper.
- **A new machine needs its key on GitHub before it pulls `dotfiles` after
  `make link`.** `bootstrap.sh` clones over HTTPS, so the first clone works
  without one.
- **Port 22 blocked** (some work networks): GitHub also serves SSH on port 443
  at `ssh.github.com`. Add this to `~/.ssh/config`:

  ```
  Host github.com
      HostName ssh.github.com
      Port 443
      User git
  ```

- **Passphrase or not.** Without a passphrase, anyone who can read `~/.ssh` can use
  the key, the same exposure as `gh`'s token in `~/.config/gh/hosts.yml`. With
  one, you need an agent, and background fetches (`git-autofetch`) fail while
  the key is locked.

## Signing commits with the same key

```bash
gh auth refresh -h github.com -s admin:ssh_signing_key
gh ssh-key add ~/.ssh/id_ed25519.pub --type signing --title "<machine> signing"
gh auth refresh -h github.com -r admin:ssh_signing_key
git config --global gpg.format ssh
git config --global user.signingkey ~/.ssh/id_ed25519.pub
git config --global commit.gpgsign true
```

GitHub registers authentication keys and signing keys separately, even when they
are the same key. In `dotfiles` the three `git config` lines land in the tracked
`git/gitconfig`, so every linked machine then needs a key at that path before it
can commit. Turn on **Require signed commits** in `main-branch-rules` only after
every machine you commit from signs.

