#!/bin/sh
# Called as verified inline text, with an empty environment and fixed system PATH.
set -eu
umask 077
cd /
export LC_ALL=C
root_uid=0
wheel_gid=0
label=local.xtools.fan.control
library=/Library
tools="$library/PrivilegedHelperTools"
daemons="$library/LaunchDaemons"
install="$tools/$label"
plist="$daemons/$label.plist"
run=/private/var/run
lock="$run/local.xtools.fan.lock"

fail() { printf '%s\n' "$1" >&2; exit 1; }
exists() { [ -e "$1" ] || [ -L "$1" ]; }
valid_hex() {
    case "$1" in *[!a-f0-9]*) return 1 ;; esac
    [ "${#1}" -eq "$2" ]
}
valid_mode() { [ "$1" = touchID ] || [ "$1" = remembered ]; }
[ "$(/usr/bin/id -u)" = "$root_uid" ] || fail '安装风扇服务需要管理员授权。'
[ "$#" = 6 ] || fail '安装参数数量不正确。'
mode=$1 owner=$2 client=$3 source_dir=$4 worker_sha=$5 service_sha=$6
case "$owner" in ''|0*|*[!0-9]*) fail '用户编号无效。' ;; esac
[ "${#owner}" -le 10 ] && [ "$owner" -ge 500 ] && [ "$owner" -le 2147483647 ] || fail '用户编号无效。'
if [ "$mode" != administrator ]; then
    valid_mode "$mode" && valid_hex "$client" 40 &&
        valid_hex "$worker_sha" 64 && valid_hex "$service_sha" 64 || fail '风扇服务安装参数无效。'
    case "$source_dir" in /*) ;; *) fail '风扇组件路径无效。' ;; esac
fi

# lstat, including the type bits, rejects links. Do not accept ACL grants on
# shared parent directories or trust just the owner of the last component.
no_acl() {
    listing=$(/bin/ls -ldne "$1") || return 1
    case "$listing" in *'
'*) return 1 ;; esac
}
trusted_dir() {
    no_acl "$1" && [ "$(/usr/bin/stat -f '%u:%g:%p' "$1")" = "$root_uid:$wheel_gid:40${2:-755}" ]
}
trusted_file() {
    no_acl "$1" && [ "$(/usr/bin/stat -f '%u:%g:%p:%l' "$1")" = "$root_uid:$wheel_gid:100$2:1" ]
}
trusted_dir "$library" && trusted_dir "$daemons" || fail '系统服务目录权限异常。'
case "$(/usr/bin/stat -f '%u:%g:%p' "$run")" in
    "$root_uid:1:40775"|"$root_uid:$wheel_gid:40755") ;;
    *) fail '风扇锁目录权限异常。' ;;
esac
# This is the same flock held by both the SMC worker and its crash guard.
safe_lock() { [ "$(/usr/bin/stat -f '%u:%p:%l' "$lock")" = "$root_uid:100600:1" ]; }
if exists "$lock"; then safe_lock || fail '风扇锁文件异常。'; fi
exec 9>>"$lock"
safe_lock && /usr/bin/lockf -s -t 0 9 || fail '风扇控制正在进行，请先恢复系统自动控制。'
if ! exists "$tools" && [ "$mode" != administrator ]; then
    /bin/mkdir "$tools"
    /usr/sbin/chown root:wheel "$tools"
    /bin/chmod 755 "$tools"
fi
if exists "$tools"; then
    trusted_dir "$tools" || { no_acl "$tools" && [ "$(/usr/bin/stat -f '%u:%g:%p' "$tools")" = "$root_uid:$wheel_gid:41755" ]; } ||
        fail '系统辅助工具目录权限异常。'
fi

# The two hashes form an ownership receipt. Rebuild the whole plist when
# checking a previous installation, including its UID, program and arguments.
manifest() {
    /bin/cat <<XML
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <!-- XToolsFan $1 XToolsFanService $2 -->
    <key>Label</key><string>$label</string>
    <key>ProgramArguments</key>
    <array>
        <string>$install/XToolsFanService</string>
        <string>$owner</string>
        <string>$3</string>
        <string>$4</string>
    </array>
    <key>MachServices</key><dict><key>$label</key><true/></dict>
    <key>AssociatedBundleIdentifiers</key><string>local.xtools.app</string>
    <key>EnablePressuredExit</key><true/>
    <key>AbandonProcessGroup</key><true/>
    <key>ExitTimeOut</key><integer>15</integer>
</dict>
</plist>
XML
}
digest() {
    result=$(/usr/bin/shasum -a 256 "$1") || return 1
    printf '%s' "${result%% *}"
}
verify_existing() {
    trusted_dir "$install" && trusted_file "$plist" 644 &&
        trusted_file "$install/XToolsFan" 700 && trusted_file "$install/XToolsFanService" 755 || return 1
    extra=$(/usr/bin/find "$install" -mindepth 1 -maxdepth 1 ! -name XToolsFan ! -name XToolsFanService -print) || return 1
    [ -z "$extra" ] || return 1
    old_client=$(/usr/bin/plutil -extract ProgramArguments.2 raw -o - "$plist") || return 1
    old_mode=$(/usr/bin/plutil -extract ProgramArguments.3 raw -o - "$plist") || return 1
    valid_hex "$old_client" 40 && valid_mode "$old_mode" || return 1
    old_worker=$(digest "$install/XToolsFan") || return 1
    old_service=$(digest "$install/XToolsFanService") || return 1
    manifest "$old_worker" "$old_service" "$old_client" "$old_mode" | /usr/bin/cmp -s - "$plist"
}

previous=no
if exists "$install" || exists "$plist"; then
    verify_existing || fail '现有服务与此用户的 XTools 安装不符，已保留原文件。'
    previous=yes
fi
# A different job can own the same label. Fail closed if the system cannot
# confirm the registered paths. No command here overrides a disabled service.
loaded() {
    if report=$(/bin/launchctl print "system/$label" 2>/dev/null); then
        printf '%s\n' "$report" | /usr/bin/grep -Fqx "$(printf '\tpath = %s' "$plist")" &&
            printf '%s\n' "$report" | /usr/bin/grep -Fqx "$(printf '\tprogram = %s' "$install/XToolsFanService")" || return 2
    else
        [ "$?" = 113 ] || return 2
        return 1
    fi
}
active=no
if loaded; then
    [ "$previous" = yes ] || fail '风扇服务名称已被占用。'
    active=yes
else
    [ "$?" = 1 ] || fail '无法确认系统服务归属。'
fi
if [ "$mode" = administrator ] && [ "$previous" = no ]; then exit 0; fi

# Read the app only as the installing user. O_NOFOLLOW_ANY (Darwin fcntl.h)
# rejects symlinks in every component at open time. Copy only bounded regular
# file bytes into an already-open private inode, never metadata or ACLs.
copy_component() {
    /usr/bin/perl -T -MFcntl=:DEFAULT -MPOSIX -e '
        use strict;
        my ($user, $path) = @ARGV;
        my ($uid) = $user =~ /\A([1-9][0-9]*)\z/ or die;
        if ($> == 0) {
            my $gid = (getpwuid($uid))[3] // die;
            $) = "$gid $gid";
            POSIX::setgid($gid) == 0 && POSIX::setuid($uid) == 0 or die;
        }
        die unless $< == $uid && $> == $uid;
        sysopen(my $input, $path, O_RDONLY | O_NONBLOCK | 0x20000000) or die;
        my @info = stat($input);
        die unless -f _ && $info[3] == 1 && $info[4] == $uid && $info[7] <= 33554432;
        my $remain = $info[7];
        while ($remain) {
            my $count = sysread($input, my $bytes, $remain > 65536 ? 65536 : $remain) or die;
            print $bytes or die;
            $remain -= $count;
        }
        close STDOUT or die;
    ' -- "$owner" "$source_dir/$1" >"$stage/new/$1" 9>&- || fail '无法安全读取风扇组件。'
    /usr/sbin/chown root:wheel "$stage/new/$1"
    /bin/chmod "$3" "$stage/new/$1"
    trusted_file "$stage/new/$1" "$3" && [ "$(digest "$stage/new/$1")" = "$2" ] &&
        /usr/bin/codesign --verify --strict "$stage/new/$1" || fail '风扇组件签名或摘要校验失败。'
}

stage=$(/usr/bin/mktemp -d "$tools/.$label.XXXXXXXX")
switching=no
committed=no
recover() {
    # Moves inside /Library preserve the original inodes. Determine progress
    # from the staged paths so a signal between two moves is recoverable.
    if [ "$mode" != administrator ] && ! exists "$stage/new.plist"; then
        if loaded; then
            /bin/launchctl bootout system "$plist" || return 1
        else
            [ "$?" = 1 ] || return 1
        fi
        /bin/mv "$plist" "$stage/new.plist" || return 1
    fi
    if [ "$mode" != administrator ] && ! exists "$stage/new"; then
        /bin/mv "$install" "$stage/new" || return 1
    fi
    if exists "$stage/old"; then /bin/mv "$stage/old" "$install" || return 1; fi
    if exists "$stage/old.plist"; then /bin/mv "$stage/old.plist" "$plist" || return 1; fi
    if [ "$active" = yes ] && ! loaded; then
        /bin/launchctl bootstrap system "$plist" || return 1
    fi
}
cleanup() {
    status=$?
    trap - EXIT
    trap '' HUP INT TERM
    if [ "$switching" = yes ] && [ "$committed" = no ]; then
        recover || fail "无法完整回滚，请检查受保护的备份 $stage。"
    fi
    for part in new old; do
        /bin/rm -f "$stage/$part.plist"
        if [ -d "$stage/$part" ]; then
            /bin/rm -f "$stage/$part/XToolsFan" "$stage/$part/XToolsFanService"
            /bin/rmdir "$stage/$part"
        fi
    done
    /bin/rmdir "$stage"
    exit "$status"
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM
trusted_dir "$stage" 700 || fail '风扇服务临时目录异常。'
if [ "$mode" != administrator ]; then
    /bin/mkdir "$stage/new"
    /usr/sbin/chown root:wheel "$stage/new"
    copy_component XToolsFan "$worker_sha" 700
    copy_component XToolsFanService "$service_sha" 755
    /bin/chmod 755 "$stage/new"
    manifest "$worker_sha" "$service_sha" "$client" "$mode" > "$stage/new.plist"
    /usr/sbin/chown root:wheel "$stage/new.plist"
    /bin/chmod 644 "$stage/new.plist"
    /usr/bin/plutil -lint -s "$stage/new.plist"
fi
switching=yes
if [ "$active" = yes ]; then
    /bin/launchctl bootout system "$plist" || fail '风扇服务未能停止。'
fi
if [ "$previous" = yes ]; then
    /bin/mv "$plist" "$stage/old.plist"
    /bin/mv "$install" "$stage/old"
fi
if [ "$mode" != administrator ]; then
    /bin/mv "$stage/new" "$install"
    /bin/mv "$stage/new.plist" "$plist"
    /bin/launchctl bootstrap system "$plist" || fail '系统未能启动风扇服务，请检查后台项目权限。'
fi
committed=yes
