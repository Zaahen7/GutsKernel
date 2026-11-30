#!/usr/bin/env bash
# Shared helpers for action.yml. Usage: source "$GITHUB_ACTION_PATH/action-helpers.sh"
# Requires KERNEL_DIR and DEFCONFIG in the environment (set by the calling workflow).

# kconfig <enable|disable> CONFIG_A CONFIG_B ...
# Enables/disables each option in $DEFCONFIG, stops at the first failure.
kconfig() {
    local action="$1" cfg
    shift
    for cfg in "$@"; do
        if "$KERNEL_DIR/scripts/config" --file "$DEFCONFIG" "--$action" "$cfg"; then
            echo "✅ ${action^}d $cfg"
        else
            echo "❌ Failed to $action $cfg"
            return 1
        fi
    done
}

# sync_repo <repo-url> <dir>
# Clones the repo if missing, otherwise discards local changes, then fetches
# all branches and tags. Leaves HEAD untouched (the caller checks out a commit).
# Fails instead of hanging: 10 min hard limit per git operation, and abort if the
# transfer stays below 1 KB/s for 60 s.
sync_repo() {
    local repo="$1" dir="$2"
    local git_net=(-c http.lowSpeedLimit=1000 -c http.lowSpeedTime=60)
    local t0

    export GIT_TERMINAL_PROMPT=0

    if [ ! -d "$dir/.git" ]; then
        echo "Cloning $repo ..."
        t0=$SECONDS
        if ! timeout 600 git "${git_net[@]}" clone "$repo" "$dir"; then
            echo "❌ Failed to clone $repo (error or timeout)"
            return 1
        fi
        echo "Clone took $((SECONDS - t0))s"
    fi

    git -C "$dir" reset --hard -q
    git -C "$dir" clean -fdq

    echo "Fetching $repo ..."
    t0=$SECONDS
    if ! timeout 600 git -C "$dir" "${git_net[@]}" fetch origin --tags; then
        echo "❌ Failed to fetch $repo (error or timeout)"
        return 1
    fi
    echo "Fetch took $((SECONDS - t0))s"
    echo "Repo synced: $dir"
}

# apply_patch <patch-file>
# Applies a patch with -p1 from the current directory and reports the result.
apply_patch() {
    local file="$1"
    if patch -p1 < "$file"; then
        echo "✅ Successfully applied: $(basename "$file")"
    else
        echo "❌ Failed to apply: $(basename "$file")"
        return 1
    fi
}

# latest_commit <repo-url> <branch>
# Prints the latest commit SHA of a branch without cloning the repo.
latest_commit() {
    local repo="$1"
    local branch="$2"
    local sha

    echo "Checking $repo ($branch)..." >&2

    sha=$(git ls-remote "$repo" "refs/heads/$branch" | awk '{print $1}')

    if [ -z "$sha" ]; then
        echo "❌ Failed to get commit SHA" >&2
        return 1
    fi

    echo "$sha"
}

# show_rej_files [root-dir]
# Finds and prints every .rej file under root-dir (default: kernel_source), skipping .git.
show_rej_files() {
    local root="${1:-kernel_source}"
    local files=() f

    while IFS= read -r -d '' f; do
        files+=("$f")
    done < <(find "$root" -name .git -prune -o -type f -name '*.rej' -print0 | LC_ALL=C sort -z)

    if [ "${#files[@]}" -eq 0 ]; then
        echo "There are no .rej files."
        return 0
    fi

    echo "Found ${#files[@]} .rej file(s)"
    echo

    for f in "${files[@]}"; do
        printf '=%.0s' {1..70}; echo
        echo "$f"
        printf '=%.0s' {1..70}; echo
        cat "$f"
        echo
    done
}
