# Committing changes to the sargo ROM

The ROM tree at `/android/lineage-24.0` holds about a thousand separate git
repositories, one per folder, managed by `repo`. Each folder (`vendor/apn`,
`device/google/bonito`, ...) has its own history and its own GitHub home, so
changes are committed and pushed inside that folder. Setting up a build
machine from scratch: `backport-tools/lineage-24.0/BUILD.md`.

---

#### Where a change goes

| Folder | Where the change is kept |
|---|---|
| `kernel/google/msm-4.9` | this repository, branch `main` (Step 3) |
| `device/google/bonito` | fork `xbill9/android_device_google_bonito`, branch `lineage-24.0` (Step 1) |
| `vendor/google/sargo` | fork `xbill9/proprietary_vendor_google_sargo`, branch `lineage-24.0` (Step 1) |
| any other folder | a patch in `backport-tools/lineage-24.0/patches/<folder>/` (Step 2) |

`sargo update` applies the patches after each `repo sync`. It stops before the
sync if a patched folder has work that is not saved as a patch.

---

#### Step 1 — Change a file in a fork

`repo sync` leaves each folder on a detached commit, so start a branch at the
fork's tip:

```
cd /android/lineage-24.0/device/google/bonito
git fetch github lineage-24.0
git checkout -B lineage-24.0 github/lineage-24.0
# edit files
git commit -am "bonito: what changed and why"
git push github HEAD:lineage-24.0
```

---

#### Step 2 — Change a file in any other folder

Commit it in the folder, then save the folder's commits as patches:

```
cd /android/lineage-24.0/vendor/apn
# edit files
git commit -am "US: what changed and why"
bash /android/android_kernel_google_msm-4.9/backport-tools/lineage-24.0/patches.sh save vendor/apn
```

Then commit the patch files in this repository (Step 3). In a folder that has no
patches yet, save before the next `repo sync`: until then the sync discards the
commit without asking.

---

#### Step 3 — Commit in this repository

This repository (kernel source plus `backport-tools`) is a single git repo,
checked out at `/android/android_kernel_google_msm-4.9`:

```
cd /android/android_kernel_google_msm-4.9
git add <files>
git commit -m "..."
git pull --rebase origin main
git push origin main
```

The ROM build reads a second copy at `/android/lineage-24.0/kernel/google/msm-4.9`,
which `repo sync` updates from GitHub. Edit and commit in the first checkout and
push; the build copy follows at the next sync.

---

#### Step 4 — Check that everything is pushed

```
cd /android/lineage-24.0 && repo status     # local edits anywhere in the tree
git -C <folder> status -sb                  # one repository: uncommitted work, or ahead of GitHub
```

`repo status` lists three untracked `PLACEHOLDER` files under
`prebuilts/clang/host/linux-x86`; they belong to the hand-fetched clang setup.

---

#### Step 5 — When a patch no longer applies

`sargo update` stops and names the folder, which it leaves at the LineageOS commit:

```
cd /android/lineage-24.0/<folder>
git am -3 /android/android_kernel_google_msm-4.9/backport-tools/lineage-24.0/patches/<folder>/*.patch
# fix the conflict, git add, git am --continue (git am --skip if LineageOS has the change now)
bash /android/android_kernel_google_msm-4.9/backport-tools/lineage-24.0/patches.sh save <folder>
```

---

#### 🔎 Tip: commit messages

Say what changed and why in the first line, prefixed with the area
(`telephony:`, `US:`, `bonito:`). Each commit becomes one patch file, so small
single-purpose commits are the easiest to carry.
