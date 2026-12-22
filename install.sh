#!/bin/bash

if command -v nmcli >/dev/null 2>&1; then
    echo "NetworkManager installed"
else
    echo "NetworkManager not installed"

    sudo apt update
    sudo apt install -y network-manager

    sudo tee /etc/NetworkManager/NetworkManager.conf > /dev/null <<EOF
[main]
plugins=keyfile

[keyfile]
unmanaged-devices=type:ethernet
EOF

    sudo tee /etc/systemd/network/10-wifi.link > /dev/null <<EOF
[Match]
Type=wlan

[Link]
Name=wlan0
EOF

    sync

    sudo systemctl enable NetworkManager
    sudo systemctl start NetworkManager
fi


# BlueZ
if command -v bluetoothctl >/dev/null 2>&1; then
    echo "BlueZ installed"
else
    echo "BlueZ not installed"

    apt update
    apt install -y bluez libsodium23

    if ! grep -q '^\[GATT\]' /etc/bluetooth/main.conf; then
        cat >> /etc/bluetooth/main.conf <<EOF

[GATT]
Channels=1
EOF
    elif ! grep -q '^Channels=1$' /etc/bluetooth/main.conf; then
        sed -i '/^\[GATT\]$/a Channels=1' /etc/bluetooth/main.conf
    fi

    # Bluetooth module blacklist disable
    if [ -f /etc/modprobe.d/blacklist.conf ]; then
        sed -i -E 's/^[[:space:]]*blacklist[[:space:]]+btbcm[[:space:]]*$/#blacklist btbcm/' /etc/modprobe.d/blacklist.conf
        sed -i -E 's/^[[:space:]]*blacklist[[:space:]]+hci_uart[[:space:]]*$/#blacklist hci_uart/' /etc/modprobe.d/blacklist.conf
    fi

    # disable-bt disable
    if [ -f /boot/firmware/config.txt ]; then
        sed -i -E 's/^[[:space:]]*(dtoverlay=disable-bt[[:space:]]*)$/#\1/' /boot/firmware/config.txt
    fi

    # BlueZ D-Bus permission
    cat > /etc/dbus-1/system.d/eslap-provision.conf <<EOF
<!DOCTYPE busconfig PUBLIC "-//freedesktop//DTD D-BUS Bus Configuration 1.0//EN"
 "http://www.freedesktop.org/standards/dbus-1.0/busconfig.dtd">
<busconfig>
  <policy user="eslap-1118">
    <allow send_destination="org.bluez"/>
    <allow receive_sender="org.bluez"/>
    <allow send_type="signal" send_interface="org.freedesktop.DBus.Properties"/>
  </policy>
</busconfig>
EOF

    # sudoers
    cat >> /etc/sudoers.d/eslap-1118 <<'EOF'

eslap-1118      ALL=NOPASSWD: /usr/sbin/ip *
# BLE 광고용 hci0의 인스턴스 1 등록/삭제에 필요한 명령을 허용한다.
eslap-1118      ALL=NOPASSWD: /usr/bin/btmgmt --index 0 add-adv -c -g -d * -s * 1
eslap-1118      ALL=NOPASSWD: /usr/bin/btmgmt --index 0 rm-adv 1
# 웹/BLE Wi-Fi 연결, 삭제, 목록 및 활성 프로필 조회.
eslap-1118      ALL=NOPASSWD: /usr/bin/nmcli dev wifi connect *
eslap-1118      ALL=NOPASSWD: /usr/bin/nmcli connection delete *
eslap-1118      ALL=NOPASSWD: /usr/bin/nmcli connection modify * ipv4.addresses * ipv4.gateway * ipv4.dns * ipv4.method manual
eslap-1118      ALL=NOPASSWD: /usr/bin/nmcli connection up *
eslap-1118      ALL=NOPASSWD: /usr/bin/nmcli device
eslap-1118      ALL=NOPASSWD: /usr/bin/nmcli connection show
eslap-1118      ALL=NOPASSWD: /usr/bin/nmcli device wifi list
eslap-1118      ALL=NOPASSWD: /usr/bin/nmcli -g GENERAL.CON-UUID device show wlan0
eslap-1118      ALL=NOPASSWD: /usr/bin/nmcli -g 802-11-wireless.ssid\,ipv4.method\,ipv4.addresses\,ipv4.gateway\,ipv4.dns connection show uuid *
# AP 설정 및 AP/클라이언트 모드 전환.
eslap-1118      ALL=NOPASSWD: /usr/bin/cp /ramdisk/eslap/tmp/hostapd.conf /etc/hostapd.conf
eslap-1118      ALL=NOPASSWD: /usr/bin/cp /ramdisk/eslap/tmp/10-ignore-interfaces.conf /etc/NetworkManager/conf.d/10-ignore-interfaces.conf
eslap-1118      ALL=NOPASSWD: /usr/bin/systemctl restart hostapd.service
eslap-1118      ALL=NOPASSWD: /usr/bin/systemctl restart NetworkManager
eslap-1118      ALL=NOPASSWD: /usr/bin/sleep 2
EOF

    systemctl enable bluetooth.service
fi

#flash off
systemctl disable --now sysstat sysstat-collect.timer sysstat-summary.timer
systemctl disable --now fwupd-refresh.timer man-db.timer dpkg-db-backup.timer e2scrub_all.timer

apt-get purge -y landscape-common
pro config set apt_news=false

systemctl disable --now esm-cache.service 2>/dev/null
systemctl disable --now apt-daily.timer apt-daily-upgrade.timer

apt-get purge -y unattended-upgrades
rm -rf /var/log/unattended-upgrades
systemctl disable unattended-upgrades
systemctl stop unattended-upgrades

# rsyslog
RSYSLOG_CONF="/etc/rsyslog.d/50-default.conf"
APPARMOR_LOCAL="/etc/apparmor.d/local/usr.sbin.rsyslogd"

# /var/log/ → /run/log/ 변경
sed -i 's|/var/log/|/run/log/rsyslog/|g' "$RSYSLOG_CONF"

# 재부팅 시 /run/log/rsyslog 자동 생성
cat > /etc/tmpfiles.d/rsyslog-volatile.conf <<'EOF'
d /run/log/rsyslog 0755 syslog syslog -
EOF

# 현재도 바로 생성
mkdir -p /run/log/rsyslog
chown syslog:syslog /run/log/rsyslog
chmod 755 /run/log/rsyslog

if ! grep -qF '/run/log/** rwk,' "$APPARMOR_LOCAL"; then
    cat >> "$APPARMOR_LOCAL" <<'EOF'

# Allow volatile logs
/run/log/ rw,
/run/log/** rwk,
EOF
fi

apparmor_parser -r /etc/apparmor.d/usr.sbin.rsyslogd

systemctl restart rsyslog

# journald: 기존 로그 수준과 보존 기간을 유지하고 RAM 사용량을 제한한다.
configure_volatile_journal() {
    local pid journals
    local conf=/etc/systemd/journald.conf.d/volatile.conf
    mkdir -p /etc/systemd/journald.conf.d || return 1

    # 최초 설치 시 설정한 로그 수준과 보존 기간 등 다른 항목은 유지한다.
    if [[ -f "$conf" ]] && grep -qxF '[Journal]' "$conf"; then
        sed -i -E '
            /^[[:space:]]*(Storage|RuntimeMaxUse)[[:space:]]*=/d
            /^\[Journal\]$/a\
Storage=volatile\
RuntimeMaxUse=32M
        ' "$conf" || return 1
    else
        printf '[Journal]\nStorage=volatile\nRuntimeMaxUse=32M\n' > "$conf" || return 1
    fi

    systemctl restart systemd-journald.service || return 1

    # 실행 중인 journald가 RAM 저널을 연 경우에만 기존 영구 로그를 삭제한다.
    pid=$(systemctl show -p MainPID --value systemd-journald.service) || return 1
    [[ $pid =~ ^[1-9][0-9]*$ ]] || return 1
    journals=$(readlink /proc/"$pid"/fd/* 2>/dev/null) || return 1
    grep -qE '^/run/log/journal/[^/]+/system[.]journal$' <<< "$journals" || return 1
    if grep -q '^/var/log/journal/' <<< "$journals"; then
        return 1
    fi
    rm -rf /var/log/journal
}

if ! configure_volatile_journal; then
    echo "WARNING: Check journald configuration and /var/log/journal cleanup." >&2
fi

systemctl stop eslap-config
systemctl stop nginx

rm -rf /usr/lib/4seils

apt-get install -y nginx libpam0g-dev sshpass

# 패키지 설치 후 업데이트 관리 도구와 sysstat을 제거한다.
# 이미지에 없는 패키지는 건너뛰고 설정만 남은 패키지도 정리한다.
purge_packages=()
for package in update-manager-core ubuntu-release-upgrader-core update-notifier-common sysstat; do
    if dpkg-query -W "$package" >/dev/null 2>&1; then
        purge_packages+=("$package")
    fi
done
if (( ${#purge_packages[@]} )); then
    DEBIAN_FRONTEND=noninteractive apt-get purge -y "${purge_packages[@]}" || echo "WARNING: AP package purge failed." >&2
fi

# 설치 과정에서 시작된 cron도 중지하고 부팅 시 자동 실행을 해제한다.
if systemctl cat cron.service >/dev/null 2>&1; then
    systemctl disable --now cron.service || echo "WARNING: Failed to disable cron." >&2
fi

rm -rf /tmp/4seils
mkdir /tmp/4seils

wget https://github.com/s4-solutions/eslap-config/raw/master/eslap-config.tgz

tar xvfz eslap-config.tgz -C /tmp/4seils

chown eslap-1118:eslap-1118 -R /tmp/4seils

cp -rf /tmp/4seils/static_files /home/eslap-1118/eslap/bin
cp -f /tmp/4seils/eslap-config /home/eslap-1118/eslap/bin
cp -f /tmp/4seils/eslap_config_pre.sh /home/eslap-1118/eslap/bin

chmod +x /home/eslap-1118/eslap/bin/eslap_config_pre.sh /home/eslap-1118/eslap/bin/eslap-config
chown eslap-1118:eslap-1118 /home/eslap-1118/eslap/bin/ -R

cp -f /tmp/4seils/nginx.conf /etc/nginx

cp -f /tmp/4seils/eslap-config.service /etc/systemd/system
systemctl daemon-reload

systemctl enable eslap-config
systemctl start eslap-config

systemctl stop nginx
systemctl start nginx

systemctl stop eslap-cam.service
systemctl disable eslap-cam.service

rm -f eslap-config.tgz
rm -rf /tmp/4seils


