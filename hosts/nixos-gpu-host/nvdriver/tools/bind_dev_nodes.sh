#!/usr/bin/env bash
# Bind-mount nvidia_rs device nodes onto standard /dev/nvidia* paths so
# unmodified CUDA/NVML userspace tools (nvidia-smi, btop, llama.cpp, PyTorch)
# work system-wide without a per-process mount namespace.
#
# Refuses to run while stock nvidia.ko is loaded (safe for Dual-GPU hosts).
set -euo pipefail

usage() {
    echo "Usage: $0 [--bind|--unbind]"
    echo "       $0 --bind|--unbind --only [ALIAS...]"
    echo "       $0 --live --only ALIAS..."
    echo "       $0 --list-bound | -h | --help"
    echo "Default: --bind. --only binds and unbinds caps only when control or UVM is selected, and"
    echo "  --unbind --only keeps them while the other of the two still opens its nvidia_rs node's device"
    echo "  at its path, or a selected one is a major-195 node it leaves open (one the kernel made)."
    echo "--live: exit 0 when the stock path of each ALIAS opens its nvidia_rs node's device and is no"
    echo "  symlink, 1 otherwise."
    echo "NV_RS_UNBIND_CLOSE_NODES=1: --unbind leaves the major-195 nodes it made with no access until the"
    echo "  next --bind gives them their node's mode and owner again (udev's, for a number nvidia_rs"
    echo "  registered a device for); such a node is not live. One at such a number, or one it cannot"
    echo "  close and record so, goes instead."
    echo "NV_RS_UNBIND_KEEP_CAPS=1: --unbind leaves caps (for a caller that tracks their users)."
    echo "NV_RS_UNBIND_DROP_CAPS=1: --unbind removes caps whatever it selects and whatever is still live,"
    echo "  as before the rules above (for a caller that unloads the driver next); not with"
    echo "  NV_RS_UNBIND_KEEP_CAPS=1."
    echo "NV_RS_BIND_LOCK_WAIT=N: --bind and --unbind wait at most N seconds for another run to finish,"
    echo "  then exit 75 having changed nothing. Without it --bind waits 60 seconds, --unbind as long as it takes."
    echo "NV_RS_BIND_CLAIM=FILE: --bind creates FILE before it keeps or changes an alias's stock path"
    echo "  (exit 1 leaving them as they are if it cannot)."
    echo "ALIAS: nvidiactl, nvidia-uvm, nvidia-modeset or nvidiaN."
}

alias_source() {
    case "$1" in
        nvidiactl) echo /dev/nvidia-rs-rmapi-ctl ;;
        nvidia-uvm) echo /dev/nvidia-rs-uvm ;;
        nvidia-modeset) echo /dev/nvidia-rs-modeset ;;
        nvidia*)
            [[ "${1#nvidia}" =~ ^(0|[1-9][0-9]*)$ ]] || return 1
            printf '/dev/nvidia-rs-rmapi-gpu%s\n' "${1#nvidia}" ;;
        *) return 1 ;;
    esac
}

if [ "${NV_RS_UNBIND_DROP_CAPS:-0}" = 1 ] && [ "${NV_RS_UNBIND_KEEP_CAPS:-0}" = 1 ]; then
    echo "NV_RS_UNBIND_DROP_CAPS=1 and NV_RS_UNBIND_KEEP_CAPS=1 cannot both be set" >&2
    usage >&2
    exit 2
fi
MODE="${1---bind}"
case "$MODE" in
    --bind|--unbind|--live) [ "$#" -eq 0 ] || shift ;;
    --list-bound) [ "$#" -eq 1 ] || { usage >&2; exit 2; }; shift ;;
    -h|--help)
        [ "$#" -eq 1 ] || { usage >&2; exit 2; }
        usage
        exit 0 ;;
    *) usage >&2; exit 2 ;;
esac
SELECTIVE=0
declare -A SELECTED=()
if [ "$#" -ne 0 ]; then
    [ "$1" = --only ] || { usage >&2; exit 2; }
    SELECTIVE=1
    shift
    for alias in "$@"; do
        alias_source "$alias" >/dev/null &&
            [ -z "${SELECTED[$alias]:-}" ] || { usage >&2; exit 2; }
        SELECTED["$alias"]=1
    done
fi
[ "$MODE" != --live ] || [ "${#SELECTED[@]}" -ne 0 ] || { usage >&2; exit 2; }
selected() {
    [ "$SELECTIVE" -eq 0 ] || [ -n "${SELECTED[$1]:-}" ]
}
ALIAS_FAILED=0
# A failed alias $1 gets no capability nodes from this run.
record_alias_failure() {
    [ "$SELECTIVE" -eq 1 ] || exit 1
    ALIAS_FAILED=1
    unset "SELECTED[$1]"
}

# NV_RS_BIND_CLAIM tells a caller that the run kept or changed a stock path: with no such file after a
# start, the wrapper's unbind leaves the path as it is, even where the start failed or was killed.
CLAIMED=0
claim() {
    [ -n "${NV_RS_BIND_CLAIM:-}" ] && [ "$CLAIMED" -eq 0 ] || return 0
    if ! : > "$NV_RS_BIND_CLAIM"; then
        echo "cannot create NV_RS_BIND_CLAIM ($NV_RS_BIND_CLAIM); leaving the stock paths as they are" >&2
        return 1
    fi
    CLAIMED=1
}
unclaim() {
    [ -n "${NV_RS_BIND_CLAIM:-}" ] && [ "$CLAIMED" -eq 1 ] || return 0
    rm -f "$NV_RS_BIND_CLAIM" && CLAIMED=0
}

# The mounts at the path $1, bottom to top, one line each: "bind" for a bind of the nvidia_rs node $2,
# "gone" for a bind of it whose node has been deleted since (a raw rmmod without --unbind lets udev
# delete the node and leaves the bind), "other" for any other mount, then the mount's "ID MAJ:MIN
# ROOT" from /proc/self/mountinfo. A bind of the node is a mount of the filesystem /dev is on, rooted
# at the node's path in it, with "//deleted" after the path once the node is gone; a mount of another
# file of that name has another root or number.
#
# The order comes from the parent IDs, not from the order mountinfo lists the mounts in. A mount made
# over another one has that one as its parent. A mount that propagates to the path from a peer or
# master of /dev while something is mounted there is put under it, though mountinfo lists it after the
# mount that is now on it, which is then the visible one. So the bottom mount at the path is the one
# on the mount /dev is on, the next one is on it, and so on up to the visible one. Mounts at the path
# that do not form one such stack (two on the same mount, or one under a mount of /dev that a later one
# hides) leave the visible one unknown, and so does a /dev whose own mounts do not.
#
# Exit status: 0 with the stack (no lines when nothing is mounted at the path), 3 when it is unknown, 4
# when mountinfo cannot be read; awk fails with others of its own. The paths compared (/dev and its
# nvidia* names) have none of the characters mountinfo escapes, so its fields are compared as they are.
MOUNTINFO=/proc/self/mountinfo
mount_stack() {
    awk -v info="$MOUNTINFO" -v path="$1" -v dir="${2%/*}" -v name="${2##*/}" '
        # The mount at the mount point p that is on the mount with the ID under: 0 for none, -1 for two.
        function on(p, under,    key) {
            key = p SUBSEP under
            if (!(key in kids)) return 0
            return kids[key] > 1 ? -1 : kid[key]
        }
        # Stacks the mounts at p from the one on the mount with the ID under into stack[1..depth],
        # bottom first: 1 when that takes in every mount at p.
        function stacked(p, under,    k, count) {
            count = mounts_at[p] + 0
            depth = 0
            while ((k = on(p, under)) > 0) {
                stack[++depth] = k
                under = id[k]
            }
            return k == 0 && depth == count
        }
        BEGIN {
            while ((got = (getline line < info)) > 0) {
                split(line, f, " ")
                n++
                id[n] = f[1]; parent[n] = f[2]; dev[n] = f[3]; root[n] = f[4]; at[n] = f[5]
                if (at[n] == path) here = 1
            }
            if (got < 0) exit 4
            if (!here) exit 0
            for (i = 1; i <= n; i++) {
                kids[at[i] SUBSEP parent[i]]++
                kid[at[i] SUBSEP parent[i]] = i
                mounts_at[at[i]]++
            }
            # The mount /dev is on: the stack at the longest mount point that is /dev or above it, whose
            # bottom mount is on one at another point.
            base = ""
            for (i = 1; i <= n; i++)
                if ((at[i] == "/" || index(dir "/", at[i] "/") == 1) && length(at[i]) > length(base))
                    base = at[i]
            under = ""
            for (i = 1; i <= n; i++) {
                if (at[i] != base) continue
                bottom = 1
                for (j = 1; j <= n; j++)
                    if (at[j] == base && id[j] == parent[i]) bottom = 0
                if (!bottom) continue
                if (under != "") exit 3
                under = parent[i]
            }
            if (under == "" || !stacked(base, under)) exit 3
            top = stack[depth]
            fs = dev[top]
            want = root[top]
            sub(/\/$/, "", want)
            want = want (base == "/" ? dir : substr(dir, length(base) + 1)) "/" name
            if (!stacked(path, id[top])) exit 3
            for (i = 1; i <= depth; i++) {
                k = stack[i]
                kind = "other"
                if (dev[k] == fs && root[k] == want) kind = "bind"
                if (dev[k] == fs && root[k] == want "//deleted") kind = "gone"
                print kind, id[k], dev[k], root[k]
            }
        }'
}

# Reads the mounts at the path $1 into STACK as mount_stack lists them for the node $2, empty when
# there are none. When they are not known it says why, and returns mount_stack's status.
read_stack() {
    local status=0
    STACK=$(mount_stack "$1" "$2") || status=$?
    case "$status" in
        0) return 0 ;;
        3) echo "cannot tell which mount at $1 is visible: $MOUNTINFO does not show them in one stack" >&2 ;;
        *) echo "cannot read $MOUNTINFO for the mounts at $1" >&2 ;;
    esac
    return "$status"
}

# The first mount in STACK, from the bottom, of one of the kinds named: its "MAJ:MIN ROOT". Fails when
# there is none.
stack_find() {
    local line
    while IFS= read -r line; do
        case " $* " in
            *" ${line%% *} "*)
                printf '%s\n' "${line#* * }"
                return 0 ;;
        esac
    done <<< "$STACK"
    return 1
}

# The nvidia_rs node $1 is what its path shows: nothing but binds of the node is mounted on it. Where
# /dev is shared, as systemd makes it, a bind of the node on a stock path joins /dev's peer group, so a
# mount made over that bind propagates onto the node itself. stat of the node's path then reads the
# mounted file, whose device number would pass a foreign mount on the stock path for the live device,
# and whose mode and owner would go to a major-195 node. Fails with 1 when it is covered, and with 2
# when its mounts cannot be told.
node_uncovered() {
    local cover
    read_stack "$1" "$1" || return 2
    if cover=$(stack_find other gone); then
        echo "cannot use $1: the mount $cover covers it" >&2
        return 1
    fi
}

# Takes the binds of the nvidia_rs node $2 off the path $1, from the visible one down, and stops at the
# first mount that is not one of them. AT is then that mount ("MAJ:MIN ROOT", empty when the path has
# none left), and COVERED is 1 when a bind of the node is under it. Nothing is unmounted that has not
# been identified: without the stack, a mount of someone else's could be taken for ours. A busy bind
# whose node is gone (a GPU that went away while a program held its stock path open, whether or not a
# new node of that name has come since) is detached lazily: the program keeps its file, and the path no
# longer leads to a number another device can be given. A busy bind of the node that is there is a
# failure.
#
# umount takes a path, not a mount: it takes off whatever is visible there when it runs. Linux has no
# unmount by mount ID, so this can only narrow the time in which another program's mount can come in
# between. Each umount follows a read of the stack that names the mount it is to take off, and the
# lazy one, which comes after a failed umount, reads the stack again and goes ahead only if the
# visible mount is still that one (the same ID, kind, number and root). What is left is a mount
# change by a privileged program between that read and the umount.
DETACHED=0
take_off_binds() {
    local dst="$1"
    local src="$2"
    local top
    AT=
    COVERED=0
    while read_stack "$dst" "$src"; do
        [ -n "$STACK" ] || return 0
        top=${STACK##*$'\n'}
        if [ "${top%% *}" = other ]; then
            AT=${top#* * }
            [ -z "$(stack_find bind gone)" ] || COVERED=1
            return 0
        fi
        if ! umount "$dst"; then
            [ "${top%% *}" = gone ] || return 1
            read_stack "$dst" "$src" || return 1
            if [ "${STACK##*$'\n'}" != "$top" ]; then
                echo "not detaching the mount at $dst lazily: the mounts there changed after the unmount failed" >&2
                return 1
            fi
            umount -l "$dst" || return 1
        fi
        DETACHED=$((DETACHED + 1))
    done
    return 1
}

# Clears the path $1 for the nvidia_rs node $2 at a bind: its earlier binds of $2 go, and a mount of
# someone else's there is theirs, which fails the alias before any bind of ours is taken off.
clear_for_bind() {
    local at claimed=$CLAIMED detached=$DETACHED
    read_stack "$1" "$2" || return 1
    if ! at=$(stack_find other); then
        claim || return 1
        if ! take_off_binds "$@"; then
            # a claim made here that no unmount has acted on yet goes: the path is as it was
            [ "$claimed" -eq 1 ] || [ "$DETACHED" -ne "$detached" ] || unclaim
            return 1
        fi
        at=$AT
    fi
    if [ -n "$at" ]; then
        echo "refusing to replace the mount at $1 ($at): it is not a bind of $2" >&2
        return 1
    fi
}

# The nvidia_rs node $1 is not a symlink: a bind would follow it, and --unbind could not tell the mount it
# makes from someone else's; a major-195 node would take the mode and owner of what it leads to.
not_symlink() {
    [ ! -L "$1" ] && return 0
    echo "cannot use $1: it is a symlink" >&2
    return 1
}

bind_one() {
    local src="$1"
    local dst="$2"
    local found=0
    [ -c "$src" ] || return "$SELECTIVE"
    not_symlink "$src" || return 1
    node_uncovered "$src" || return 1
    if [ -L "$dst" ]; then
        # Always replace symlinks with real bind mounts: nvidia-ctk cdi generate skips symlinks (#158).
        claim || return 1
        rm -f "$dst" || return 1
    fi
    STACK=$(mount_stack "$dst" "$src") || found=$?
    if { [ "$found" -eq 0 ] && [ -n "$STACK" ]; } || [ "$found" -eq 3 ]; then
        local src_dev dst_dev
        src_dev=$(stat -Lc '%t:%T' "$src") || return 1
        dst_dev=$(stat -Lc '%t:%T' "$dst" 2>/dev/null || true)
        # A mount with the source's device number still opens the live device, stale or not, and whatever
        # is under it: keep it rather than unmount it and risk leaving the alias offline if the new bind
        # fails. When the visible one is a bind of an earlier node of the source's name, gone since
        # (rmmod nvidia_rs without --unbind, a stop whose unbind did not run), the path shows that
        # node's deleted inode with its old mode and owner, and the kernel mounts nothing over a deleted
        # file: the bind stays and takes the live node's mode and owner. A visible bind of the live node
        # has them already; any other mount, or a stack whose order is unknown, stays as it is.
        if [ "$dst_dev" = "$src_dev" ]; then
            claim || return 1
            if [ "$found" -eq 0 ]; then
                case "${STACK##*$'\n'}" in
                    gone\ *) follow_source "$src" "$dst" || return 1 ;;
                esac
            fi
            return 0
        fi
    fi
    clear_for_bind "$dst" "$src" || return 1
    local created_stub=0
    if [ ! -e "$dst" ]; then
        touch "$dst" || return 1
        created_stub=1
    fi
    if ! mount --bind "$src" "$dst"; then
        if [ "$created_stub" -eq 1 ]; then
            rm -f "$dst"
        fi
        return 1
    fi
}

# A major-195 node stands in for an nvidia_rs node, as a bind mount does, so it gets that node's mode
# and owner: a udev rule that limits access to the nvidia_rs nodes then covers the stock path too. On
# the way the node never gives more access than its old or its new settings do: the mode is narrowed to
# what both allow, then the owner changes, then the node takes the source's mode. All three come from
# one stat of the source, and the update is done again if the source has changed since.
follow_source() {
    local src="$1"
    local dst="$2"
    local have want narrow mode uid gid
    node_uncovered "$src" || return 1
    want=$(stat -Lc '%a %u %g' "$src") || return 1
    for _ in 1 2 3; do
        have=$(stat -Lc '%a %u %g' "$dst") || return 1
        if [ "$have" != "$want" ]; then
            read -r mode uid gid <<< "$want"
            narrow=$(printf '%o' $((8#${have%% *} & 8#$mode)))
            if ! { { [ "$narrow" = "${have%% *}" ] || chmod "$narrow" "$dst"; } &&
                chown "$uid:$gid" "$dst" && chmod "$mode" "$dst"; }; then
                return 1
            fi
            have=$want
        fi
        want=$(stat -Lc '%a %u %g' "$src") || return 1
        [ "$have" != "$want" ] || return 0
    done
    echo "cannot give $dst the mode and owner of $src: they keep changing" >&2
    return 1
}

# Each run that makes a major-195 node makes it in a directory of its own in /dev, so that the rename
# onto the stock path is one step on one filesystem: mktemp -d makes the directory, with mode 0700 and
# root as its owner, when the run's first node needs it. Its path goes into STAGING_RECORD before any
# node is made in it, and the run removes it as it exits. A run cut short leaves it, holding at most a
# node that only root can reach, and the next --bind or --unbind removes it. Only the directories
# recorded are removed: a /dev/.nvdriver* that is not in the record is not the script's. A run cut
# short between mktemp and the record leaves an empty directory that only root can enter, on the
# tmpfs /dev, until the next boot. Each line of the record is the directory's path, its identity
# (`stat -c %d:%i`) and its parent's, so a directory put at that path since is not taken for it, and
# one that a mount over /dev hides is not taken for gone.
STAGING_PREFIX=/dev/.nvdriver.
STAGING_RECORD=/run/nvdriver/staging
STAGING=
STAGING_ID=
STAGING_PARENT=
staging_dir() {
    [ -z "$STAGING" ] || return 0
    [ "$STAGING_BLOCKED" -eq 0 ] || return 1
    STAGING=$(mktemp -d "${STAGING_PREFIX}XXXXXX") || return 1
    if ! { STAGING_ID=$(node_identity "$STAGING") && STAGING_PARENT=$(node_identity "${STAGING%/*}") &&
        printf '%s %s %s\n' "$STAGING" "$STAGING_ID" "$STAGING_PARENT" >> "$STAGING_RECORD"; }; then
        rmdir "$STAGING" || true
        STAGING=
        return 1
    fi
    trap drop_staging EXIT
}

# Whether $1 is a name mktemp gives a staging directory: STAGING_PREFIX and six letters or digits.
staging_name() {
    local tail="${1#"$STAGING_PREFIX"}"
    [ "$tail" != "$1" ] && [ "${#tail}" -eq 6 ] && [[ "$tail" != *[![:alnum:]]* ]]
}

# Removes the staging directory $1, of the identity $2 in the parent of the identity $3, and what is in
# it, if it is still that one: a directory, not a symlink, with nothing mounted on it or on a node in
# it. While the parent is another one, a mount over it hides what is at the path, and a later run
# tries again. Anything else at the path is left alone, and so is a directory in it, which only root
# can have put there; the script says so. Fails with 2 when a later run can try again (a node in it
# included), else with 1 when what stays is the script's no longer.
remove_staging() {
    local dir="$1"
    local id="$2"
    local parent="$3"
    local left now made kept=0 foreign=0
    if [ "$(node_identity "${dir%/*}" 2>/dev/null || true)" != "$parent" ]; then
        echo "leaving $dir for now: ${dir%/*} is not the directory it was made in" >&2
        return 2
    fi
    if [ -L "$dir" ] || { [ -e "$dir" ] && [ ! -d "$dir" ]; }; then
        echo "leaving $dir: it is not a directory" >&2
        return 1
    fi
    [ -d "$dir" ] || return 0
    # a mount on it shows another directory's identity
    read_stack "$dir" "$dir" || return 2
    if [ -n "$STACK" ]; then
        echo "leaving $dir for now: something is mounted on it" >&2
        return 2
    fi
    if ! now=$(node_identity "$dir"); then
        echo "leaving $dir for now: cannot read its identity" >&2
        return 2
    fi
    if [ "$now" != "$id" ]; then
        echo "leaving $dir: it is not the directory a run made there" >&2
        return 1
    fi
    for left in "$dir"/* "$dir"/.[!.]* "$dir"/..?*; do
        if [ -d "$left" ] && [ ! -L "$left" ]; then
            echo "leaving $dir: it holds the directory $left, which the script did not make" >&2
            foreign=1
        elif [ -e "$left" ] || [ -L "$left" ]; then
            # a mount on the node shows the mounted file's identity, which can be another node's
            # record; the node and its record stay until nothing is mounted on it
            if ! read_stack "$left" "$left"; then
                kept=1
                continue
            fi
            if [ -n "$STACK" ]; then
                echo "leaving $left for now: something is mounted on it" >&2
                kept=1
                continue
            fi
            # a node a run cut short left here never had its path: its record goes first, so that
            # the line stays for a later run while either cannot be removed
            made=
            [ -L "$left" ] || made=$(node_identity "$left" 2>/dev/null) || made=
            if [ -n "$made" ] && [ -e "$MAJOR_RECORDS/$made" ] && ! rm -f "$MAJOR_RECORDS/$made"; then
                kept=1
            elif ! rm -f "$left"; then
                kept=1
            fi
        fi
    done
    [ "$kept" -eq 0 ] || return 2
    [ "$foreign" -eq 0 ] || return 1
    rmdir "$dir" || return 2
}

# Replaces the file $1 with the lines $2 and on, so that no reader finds it part written.
replace_file() {
    local file="$1"
    shift
    printf '%s\n' "$@" > "$file.new" && mv -f "$file.new" "$file"
}

# The staging directories a later run is to try to remove again.
STAGING_KEPT=()
write_staging_record() {
    [ "$STAGING_BLOCKED" -eq 0 ] || return 0
    if [ "${#STAGING_KEPT[@]}" -eq 0 ]; then
        rm -f "$STAGING_RECORD"
    else
        replace_file "$STAGING_RECORD" "${STAGING_KEPT[@]}"
    fi
}

# The EXIT trap of a run that made STAGING: the directory goes, and the record with it, unless
# something in the directory stays for the next run to remove. The run keeps its own status.
# shellcheck disable=SC2329 # run only by that trap
drop_staging() {
    local status=$?
    if remove_staging "$STAGING" "$STAGING_ID" "$STAGING_PARENT"; then
        write_staging_record || true
    fi
    exit "$status"
}

# Removes the staging directories that runs cut short left, as STAGING_RECORD lists them. The record
# keeps those a later run can try again; what stays in the others is the script's no longer. A line
# that is not a staging directory's name is not followed. A record that cannot be read or rewritten
# stays as it is, and the run makes no staging directory: nothing else depends on it.
STAGING_BLOCKED=0
clear_staging() {
    local dir id parent status lines
    [ -e "$STAGING_RECORD" ] || return 0
    if ! lines=$(cat "$STAGING_RECORD"); then
        echo "keeping $STAGING_RECORD: it cannot be read, and no node is made until it can" >&2
        STAGING_BLOCKED=1
        return 0
    fi
    if [ -n "$lines" ]; then
        while read -r dir id parent; do
            if staging_name "$dir" && [ -n "$parent" ]; then
                status=0
                remove_staging "$dir" "$id" "$parent" || status=$?
                [ "$status" -ne 2 ] || STAGING_KEPT+=("$dir $id $parent")
            else
                echo "ignoring \"$dir\" in $STAGING_RECORD: it is not a staging directory's line" >&2
            fi
        done <<< "$lines"
    fi
    if ! write_staging_record; then
        echo "keeping $STAGING_RECORD as it is: it cannot be rewritten, and no node is made until it can" >&2
        STAGING_BLOCKED=1
    fi
}

# One empty file per node made here, named by its %d:%i; devtmpfs reuses an inode number only after a 32-bit wrap.
MAJOR_RECORDS=/run/nvdriver/major
node_identity() {
    stat -Lc '%d:%i' "$1"
}

# The record is written before the rename, which keeps the inode, so the path never shows the node without it.
# The node goes in place with no access and a pending record, and only then takes its mode and owner:
# udev's for the stock name where nvidia_rs registered a device for the number (compat_chardev_major=1),
# as align_major_node says, else its source's as they are by then. It keeps both if that fails.
make_major_node() {
    local src="$1"
    local dst="$2"
    local minor="$3"
    local new made="" replaced=""
    staging_dir || return 1
    new="$STAGING/${dst##*/}"
    mknod -m 0 "$new" c 195 "$minor" || return 1
    if ! { mkdir -p "$MAJOR_RECORDS" && made=$(node_identity "$new") && echo pending > "$MAJOR_RECORDS/$made" &&
        clear_for_bind "$dst" "$src" &&
        { [ -L "$dst" ] || [ ! -c "$dst" ] || replaced=$(node_identity "$dst"); } &&
        mv -fT "$new" "$dst"; }; then
        rm -f "$new" ${made:+"$MAJOR_RECORDS/$made"}
        return 1
    fi
    [ -z "$replaced" ] || rm -f "$MAJOR_RECORDS/$replaced" || true
    if [ -e "/sys/dev/char/195:$minor" ]; then
        udev_reapply "$dst" "$minor" || return 1
    else
        follow_source "$src" "$dst" || return 1
    fi
    : > "$MAJOR_RECORDS/$made"
}

# udev applies its rules for the stock name of the device 195:$2 to the node $1 again, through a replayed add
# so that rules for add alone count too. --settle has no deadline of its own, and the run holds its lock.
udev_reapply() {
    timeout 30 udevadm trigger --action=add --settle "/sys/dev/char/195:$2" && return 0
    echo "udev did not give $1 a mode again" >&2
    return 1
}

# --unbind keeps major-195 nodes, so one made here can still carry an earlier node's mode and owner:
# another GPU's at that minor, or an older policy. Each bind brings it in line with its source. A node
# whose identity has no record was not made here, and is left in place. A number nvidia_rs registered
# a device for (compat_chardev_major=1) takes its mode and owner from the udev rules for its stock
# name, which udev applies when the device appears: a node made here whose record is not empty
# since (an --unbind closed it, or a run changing its mode was cut short) has udev apply them again,
# through a replayed add so that rules for add alone count too, and is left in place otherwise. Its
# record says "pending" while that happens, and the node is open again once the record is empty.
align_major_node() {
    local src="$1"
    local dst="$2"
    local minor="$3"
    claim || return 1
    made_here "$dst" || return 0
    [ ! -s "$RECORD" ] || replace_file "$RECORD" pending || return 1
    if [ ! -e "/sys/dev/char/195:$minor" ]; then
        follow_source "$src" "$dst" || return 1
    elif [ -s "$RECORD" ]; then
        udev_reapply "$dst" "$minor" || return 1
    fi
    [ ! -s "$RECORD" ] || : > "$RECORD"
}

# A node at the path $1 that the script made, as its record (then RECORD) says.
made_here() {
    local made
    [ ! -L "$1" ] && [ -c "$1" ] && made=$(node_identity "$1") && RECORD="$MAJOR_RECORDS/$made" &&
        [ -f "$RECORD" ]
}

# A node made here that NV_RS_UNBIND_CLOSE_NODES=1 left with no access, as its record says (mode 0 can
# also be the policy) and its mode 0 still shows: udev can give it a mode again on its own. One whose
# record says "pending" may have any mode, and counts as open.
closed_here() {
    made_here "$1" && [ "$(cat "$RECORD" 2>/dev/null)" = closed ] && [ "$(stat -Lc %a "$1" 2>/dev/null)" = 0 ]
}

# Leaves the major-195 node $1 that the script made (RECORD) with no access until the next bind makes it
# again. udev gives a node at a number nvidia_rs registered a device for a mode again on any event for
# that device, queued or replayed, and one that cannot be closed and recorded so keeps its old mode:
# those go instead.
close_major_node() {
    local dst="$1"
    local minor=255
    [ "${dst##*/}" = nvidiactl ] || minor=${dst##*/nvidia}
    if [ -e "/sys/dev/char/195:$minor" ]; then
        echo "removing $dst: a udev event for 195:$minor would give it a mode again" >&2
    elif replace_file "$RECORD" pending && chmod 0 "$dst" && replace_file "$RECORD" closed; then
        return 0
    else
        echo "removing $dst: it cannot be closed and recorded so in $RECORD" >&2
    fi
    rm -f "$dst" || return 1
    rm -f "$RECORD.new" "$RECORD" 2>/dev/null || true
}

# The major-195 node at the path $2 for the nvidia_rs node $1, with the minor $3: a node with that
# number already there is aligned, and anything else at the path is replaced by a new one. A mount of
# someone else's that shows a node with that number is theirs, and keeps its mode and owner.
major_node() {
    local at
    [ -c "$1" ] || return "$SELECTIVE"
    not_symlink "$1" || return 1
    node_uncovered "$1" || return 1
    if [ ! -L "$2" ] && [ -c "$2" ] && [ "$(stat -Lc '%t:%T' "$2" 2>/dev/null || true)" = "$(printf 'c3:%x' "$3")" ]; then
        read_stack "$2" "$1" || return 1
        if at=$(stack_find other); then
            echo "leaving the mount at $2 ($at) as it is: it shows a node with the stock numbers" >&2
            return 0
        fi
        align_major_node "$@"
    else
        make_major_node "$@"
    fi
}

# The /proc/devices names $1 (an ERE) have major 195.
major_registered() {
    grep -qE "^\s*195\s+($1)\$" /proc/devices 2>/dev/null
}

# Stock nvidia.ko is loaded. nvidia_rs presents /sys/module/nvidia as a symlink to itself whenever it owns
# the major-195 nodes (standard or compat_chardev_major registration), so a symlink is not stock.
stock_nvidia_loaded() {
    [ -d /sys/module/nvidia ] && [ ! -L /sys/module/nvidia ]
}

# Stock nvidia-modeset.ko is loaded (not nvidia_rs_modeset's /sys/module/nvidia_modeset compat symlink).
stock_nvidia_modeset_loaded() {
    [ -d /sys/module/nvidia_modeset ] && [ ! /sys/module/nvidia_modeset -ef /sys/module/nvidia_rs_modeset ]
}

# The alias $1 is live: its stock path opens the device of its nvidia_rs node, which is there (a bind
# of the node or of one of its number gone since, or for the control and GPU aliases a major-195 node
# while nvidia_rs has that number). A node left after its nvidia_rs node has gone (rmmod) and any
# other device at the path are not, and neither is a source that is a symlink, which no bind is of.
# With covered, binds hidden under other mounts count too; with major, only a major-195 node does.
live_alias() {
    local dst="/dev/$1"
    local src opens top numbers status=0
    src=$(alias_source "$1")
    [ -c "$src" ] && [ ! -L "$src" ] || return 1
    if [ "${2:-}" = covered ]; then
        # A bind of the node on the stock path counts whatever the path shows, also one under another
        # mount (an unbind that failed), to open the node once that goes; so do mounts that cannot be told.
        # A visible bind of an earlier node that had another number opens that number, and does not.
        read_stack "$dst" "$src" || return 0
        top=${STACK##*$'\n'}
        if [ "${top%% *}" = gone ] && opens=$(stat -Lc '%t:%T' "$dst" 2>/dev/null) &&
            numbers=$(stat -Lc '%t:%T' "$src" 2>/dev/null) && [ "$opens" != "$numbers" ]; then
            STACK=${STACK%"$top"}
        fi
        ! stack_find bind gone > /dev/null || return 0
    fi
    [ -c "$dst" ] && ! closed_here "$dst" || return 1
    opens=$(stat -Lc '%t:%T' "$dst" 2>/dev/null) || return 1
    if [ "${2:-}" != major ] && [ "$opens" = "$(stat -Lc '%t:%T' "$src" 2>/dev/null || true)" ]; then
        [ "${2:-}" = covered ] || { node_uncovered "$src"; return; }
        # A mount over both paths shows its own device at each; with no bind under it, it does not count.
        node_uncovered "$src" 2>/dev/null || status=$?
        [ "$status" -ne 1 ]
        return
    fi
    # stock nvidia.ko registers major 195 under the same names, and then the node is its own
    ! stock_nvidia_loaded || return 1
    case "$1" in
        nvidiactl) [ "$opens" = c3:ff ] && major_registered 'nvidia-ctl|nvidiactl' ;;
        nvidia[0-9]*) [ "$opens" = "$(printf 'c3:%x' "${1#nvidia}")" ] && major_registered 'nvidia-gpu|nvidia' ;;
        *) return 1 ;;
    esac
}

# The alias $1 is still live once the selected aliases are torn down: one the run did not select, or
# with --only a selected one whose path is a major-195 node of nvidia_rs's that the teardown leaves
# open, such as the /dev/nvidiactl the kernel made.
live_after_unbind() {
    if ! selected "$1"; then
        live_alias "$1" covered
    else
        [ "$SELECTIVE" -eq 1 ] && live_alias "$1" major
    fi
}

unbind_one() {
    local dst="$1"
    local src="$2"
    # Every bind of the node at the path goes, not only the visible one: a bind made over an older one
    # (its node gone and back since) would otherwise show again once the newer one is removed. A caller
    # cleaning up after a failed or refused --bind can meet someone else's mount there; leave it, and go
    # on to the other aliases and caps. If it covers a bind of ours, that bind cannot be removed until it
    # goes, which is a failure for the caller.
    take_off_binds "$dst" "$src" || return 1
    if [ -n "$AT" ]; then
        if [ "$COVERED" -eq 1 ]; then
            echo "cannot remove the bind of $src at $dst: the mount $AT covers it" >&2
            return 1
        fi
        echo "leaving the mount at $dst ($AT): it is not a bind of $src" >&2
        return 0
    fi
    # Clean up empty regular-file stub created by bind_one even if already unmounted
    # (never delete real char device nodes, symlinks, or non-empty files).
    if [ ! -L "$dst" ] && [ -f "$dst" ] && [ ! -s "$dst" ]; then
        rm -f "$dst" || return 1
    fi
}

# --bind and --unbind change the stock paths, the staging directories and the records in /run/nvdriver,
# so they run one at a time, whoever starts them: install.sh's nvdriver-devnodes.service,
# tools/dev_reload.sh, a run by hand or the NixOS units. The NixOS wrapper (nvdriver-bind-node) holds
# /run/nvdriver/lock around each run and leaves it open in the descriptor the script inherits. The
# script's lock is a file of its own: flock on a second open of the wrapper's file would wait for the
# wrapper, which waits for the script. They nest in that order, the wrapper's lock and then the
# script's. A run that cannot have the lock within LOCK_WAIT seconds exits with LOCK_BUSY (EX_TEMPFAIL
# in sysexits.h) before it changes anything, so that a caller can tell it from a run that failed part
# way; flock failing otherwise exits 1, also before any change. Unless NV_RS_BIND_LOCK_WAIT is set, a
# --bind waits 60 seconds and an --unbind as long as it takes: a stop such as nvdriver-devnodes.service's
# has no retry, and is not to skip its teardown because another run is slow. --list-bound changes
# nothing and takes no lock.
LOCK=/run/nvdriver/bind_dev_nodes.lock
LOCK_WAIT=${NV_RS_BIND_LOCK_WAIT:-}
LOCK_BUSY=75
# A bind over stock NVIDIA modules is refused: the stock paths are theirs.
refuse_stock_modules() {
    if stock_nvidia_loaded \
        || { [ -d /sys/module/nvidia_uvm ] && [ ! /sys/module/nvidia_uvm -ef /sys/module/nvidia_rs ]; } \
        || [ -d /sys/module/nvidia_drm ]; then
        echo "ABORT: stock NVIDIA kernel module (nvidia/nvidia_uvm/nvidia_drm) is loaded; refusing to overwrite /dev/nvidia*." >&2
        exit 1
    fi
}

# A refused --bind changes nothing, the staging directories included.
if [ "$MODE" = --bind ]; then
    # A bind-mount made inside a container/unshare mount namespace is invisible to the host: nvidia-smi
    # still enumerates, but cuInit then fails with NO_DEVICE (#367). Refuse unless explicitly overridden.
    # PID 1 of a container with its own PID namespace shares the container's mount namespace, so the
    # namespace comparison alone misses that case; the container markers cover it.
    if [ "${NV_RS_BIND_ALLOW_NONHOST_NS:-0}" != 1 ] \
        && { [ -e /.dockerenv ] || [ -e /run/.containerenv ] \
            || { [ -e /proc/1/ns/mnt ] && [ -e /proc/self/ns/mnt ] \
                && [ ! /proc/1/ns/mnt -ef /proc/self/ns/mnt ]; }; }; then
        echo "ABORT: not in the host mount namespace (container marker present or mount namespace differs from PID 1); bind mounts would not reach host processes. Run on the host, or set NV_RS_BIND_ALLOW_NONHOST_NS=1 to bind for this namespace only." >&2
        exit 1
    fi
    refuse_stock_modules
fi
if [ "$MODE" = --bind ] || [ "$MODE" = --unbind ]; then
    if [ -n "$LOCK_WAIT" ] && [[ ! "$LOCK_WAIT" =~ ^[0-9]+$ ]]; then
        echo "NV_RS_BIND_LOCK_WAIT is not a number of seconds: $LOCK_WAIT" >&2
        exit 2
    fi
    [ -n "$LOCK_WAIT" ] || [ "$MODE" = --unbind ] || LOCK_WAIT=60
    [ -d "${LOCK%/*}" ] || mkdir -p "${LOCK%/*}" || exit 1
    exec 8> "$LOCK" || exit 1
    status=0
    flock -E "$LOCK_BUSY" ${LOCK_WAIT:+-w "$LOCK_WAIT"} 8 || status=$?
    if [ "$status" -eq "$LOCK_BUSY" ]; then
        echo "cannot take $LOCK${LOCK_WAIT:+ within $LOCK_WAIT seconds}: another run of the script holds it" >&2
        exit "$LOCK_BUSY"
    elif [ "$status" -ne 0 ]; then
        echo "cannot take $LOCK: flock failed with status $status" >&2
        exit 1
    fi
    # the lock keeps out other runs, not a module load while this one waited for it
    [ "$MODE" != --bind ] || refuse_stock_modules
    clear_staging
fi

case "$MODE" in
    --live)
        # nvidia-ctk cdi generate skips a symlink at the stock path (#158)
        for alias in "${!SELECTED[@]}"; do
            [ ! -L "/dev/$alias" ] && live_alias "$alias" || exit 1
        done
        exit 0 ;;
    --list-bound)
        # An alias is listed when every mount at it is a bind of its own node: one left by a raw rmmod
        # (its node deleted), or one of the live node, which the path then opens. Any other mount there,
        # over or under one of ours, is refused, and so are mounts whose order mountinfo does not settle:
        # a reload would leave that mount on the alias, or could not take ours off from under it.
        for dst in /dev/nvidiactl /dev/nvidia-uvm /dev/nvidia-modeset /dev/nvidia[0-9]*; do
            alias=${dst##*/}
            src=$(alias_source "$alias") || continue
            [ -e "$dst" ] || [ -L "$dst" ] || continue
            refuse=0
            read_stack "$dst" "$src" || refuse=$?
            [ "$refuse" -eq 0 ] || [ "$refuse" -eq 3 ] || exit 1
            [ "$refuse" -ne 0 ] || [ -n "$STACK" ] || continue
            [ -z "$(stack_find other)" ] || refuse=1
            case "${STACK##*$'\n'}" in
                bind\ *)
                    if [ -L "$dst" ] || [ -L "$src" ] || [ ! -c "$src" ] || [ ! "$dst" -ef "$src" ]; then
                        refuse=1
                    fi ;;
            esac
            if [ "$refuse" -ne 0 ]; then
                echo "refusing unrelated mount at $dst" >&2
                exit 1
            fi
            printf '%s\n' "$alias"
        done
        exit 0 ;;
    --bind)
        if [ "$SELECTIVE" -eq 1 ]; then
            for alias in "${!SELECTED[@]}"; do
                src=$(alias_source "$alias")
                if [ ! -c "$src" ] || { [ "$alias" = nvidia-modeset ] && stock_nvidia_modeset_loaded; }; then
                    echo "cannot restore selected alias $alias from $src" >&2
                    ALIAS_FAILED=1
                    unset "SELECTED[$alias]"
                fi
            done
        fi
        if [ "$SELECTIVE" -eq 0 ] && [ ! -c /dev/nvidia-rs-rmapi-ctl ]; then
            echo "ABORT: /dev/nvidia-rs-rmapi-ctl not found (is nvidia_rs loaded?)." >&2
            exit 1
        fi
        # When nvidia_rs registered major 195 directly (stock nvidia.ko unloaded),
        # /dev/nvidiactl (195:255) and /dev/nvidia0 (195:0) already route to nvidia_rs;
        # do not shadow them with misc (major 10) nodes because libnvidia-ml checks major==195.
        if selected nvidiactl && major_registered 'nvidia-ctl|nvidiactl'; then
            major_node /dev/nvidia-rs-rmapi-ctl /dev/nvidiactl 255 || record_alias_failure nvidiactl
        elif selected nvidiactl; then
            bind_one /dev/nvidia-rs-rmapi-ctl /dev/nvidiactl || record_alias_failure nvidiactl
        fi
        # Enumerate requested GPU sources even if one disappears after preflight.
        gpu_sources=(/dev/nvidia-rs-rmapi-gpu[0-9]*)
        if [ "$SELECTIVE" -eq 1 ]; then
            gpu_sources=()
            for alias in "${!SELECTED[@]}"; do
                case "$alias" in nvidia[0-9]*) gpu_sources+=("$(alias_source "$alias")") ;; esac
            done
        fi
        if major_registered 'nvidia-ctl|nvidiactl' && major_registered 'nvidia-gpu|nvidia'; then
            for src in "${gpu_sources[@]}"; do
                if [ ! -c "$src" ]; then
                    [ "$SELECTIVE" -eq 0 ] || record_alias_failure "nvidia${src#/dev/nvidia-rs-rmapi-gpu}"
                    continue
                fi
                idx="${src#/dev/nvidia-rs-rmapi-gpu}"
                selected "nvidia${idx}" || continue
                major_node "$src" "/dev/nvidia${idx}" "$idx" || record_alias_failure "nvidia${idx}"
            done
        else
            for src in "${gpu_sources[@]}"; do
                if [ ! -c "$src" ]; then
                    [ "$SELECTIVE" -eq 0 ] || record_alias_failure "nvidia${src#/dev/nvidia-rs-rmapi-gpu}"
                    continue
                fi
                idx="${src#/dev/nvidia-rs-rmapi-gpu}"
                selected "nvidia${idx}" || continue
                bind_one "$src" "/dev/nvidia${idx}" || record_alias_failure "nvidia${idx}"
            done
        fi
        if selected nvidia-uvm; then
            bind_one /dev/nvidia-rs-uvm /dev/nvidia-uvm || record_alias_failure nvidia-uvm
        fi
        if selected nvidia-modeset; then
            if [ -c /dev/nvidia-rs-modeset ] && ! stock_nvidia_modeset_loaded; then
                bind_one /dev/nvidia-rs-modeset /dev/nvidia-modeset || record_alias_failure nvidia-modeset
            elif [ "$SELECTIVE" -eq 1 ]; then
                record_alias_failure nvidia-modeset
            fi
        fi
        caps_major=$(awk '/^Character devices:/{c=1;next} /^Block devices:/{c=0} c && $2 == "nvidia-caps" { print $1; exit }' /proc/devices 2>/dev/null || true)
        if [ -n "$caps_major" ] && { selected nvidiactl || selected nvidia-uvm; }; then
            # shellcheck disable=SC2174 # keep upstream's intended dir mode
            mkdir -p -m 755 /dev/nvidia-caps
            for minor in 1 2 4323; do
                cap_node="/dev/nvidia-caps/nvidia-cap${minor}"
                # Match stock os.c (OS_RUGO for mig/monitor, OS_RUSR for mig/config and
                # fabric-imex-mgmt) and kernel-open/nvidia/rmapi_node.c nv_rs_proc_cap_show.
                if [ "$minor" -eq 2 ]; then
                    cap_mode=444
                else
                    cap_mode=400
                fi
                if [ -L "$cap_node" ] || { [ -e "$cap_node" ] && [ ! -c "$cap_node" ]; }; then
                    rm -f "$cap_node"
                fi
                if [ -c "$cap_node" ]; then
                    cur_dev=$(stat -Lc '%t:%T' "$cap_node" 2>/dev/null || true)
                    want_dev=$(printf '%x:%x' "$caps_major" "$minor")
                    if [ "$cur_dev" != "$want_dev" ]; then
                        rm -f "$cap_node"
                    fi
                fi
                if [ ! -c "$cap_node" ]; then
                    mknod -m "$cap_mode" "$cap_node" c "$caps_major" "$minor"
                fi
                chmod "$cap_mode" "$cap_node"
            done
        fi
        ;;
    --unbind)
        for dst in /dev/nvidiactl /dev/nvidia-uvm /dev/nvidia-modeset /dev/nvidia[0-9]*; do
            # A shell glob also matches suffixes such as nvidia0-backup.
            case "${dst##*/}" in
                nvidiactl|nvidia-uvm|nvidia-modeset|nvidia0) ;;
                nvidia[1-9]*)
                    case "${dst##*/nvidia}" in *[!0-9]*) continue ;; esac
                    ;;
                *) continue ;;
            esac
            [ -e "$dst" ] || continue
            selected "${dst##*/}" || continue
            # Do not remove further aliases or caps after a teardown failure.
            unbind_one "$dst" "$(alias_source "${dst##*/}")" || exit 1
            # a mount left on the path is someone else's, and so is the node it shows
            if [ "${NV_RS_UNBIND_CLOSE_NODES:-0}" = 1 ] && [ -z "$AT" ] && made_here "$dst"; then
                close_major_node "$dst" || exit 1
            fi
        done
        # As with --bind, a selection covers the capability nodes only through the control or UVM alias,
        # and it keeps them while the one of the two it did not select is live, or a selected one is a
        # major-195 node it leaves open (a /dev/nvidiactl the kernel made): what opens that path may
        # still use them. A node NV_RS_UNBIND_CLOSE_NODES=1 closed is not live while it has mode 0. A caller that
        # tracks which still use the capability nodes leaves them in place with
        # NV_RS_UNBIND_KEEP_CAPS=1. One that unloads the driver next
        # (tools/dev_reload.sh) removes them with NV_RS_UNBIND_DROP_CAPS=1, whatever it selects and
        # whatever is still live, as every --unbind did before these rules: the unload releases the
        # major they have.
        if ! stock_nvidia_loaded && [ -d /dev/nvidia-caps ] \
            && { [ "${NV_RS_UNBIND_DROP_CAPS:-0}" = 1 ] \
                || { { selected nvidiactl || selected nvidia-uvm; } && [ "${NV_RS_UNBIND_KEEP_CAPS:-0}" != 1 ] \
                    && ! live_after_unbind nvidiactl && ! live_after_unbind nvidia-uvm; }; }; then
            for cap_node in /dev/nvidia-caps/nvidia-cap1 /dev/nvidia-caps/nvidia-cap2 /dev/nvidia-caps/nvidia-cap4323; do
                [ -c "$cap_node" ] && rm -f "$cap_node"
            done
            rmdir /dev/nvidia-caps 2>/dev/null || true
        fi
        ;;
esac
exit "$ALIAS_FAILED"
