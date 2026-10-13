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

JOURNALD_CONF="/etc/systemd/journald.conf"
RSYSLOG_CONF="/etc/rsyslog.d/50-default.conf"
APPARMOR_LOCAL="/etc/apparmor.d/local/usr.sbin.rsyslogd"

# Storage 설정
if grep -qE '^[#[:space:]]*Storage=' "$JOURNALD_CONF"; then
    sed -i -E 's|^[#[:space:]]*Storage=.*|Storage=volatile|' "$JOURNALD_CONF"
else
    sed -i '/^\[Journal\]/a Storage=volatile' "$JOURNALD_CONF"
fi

# 최대 journal 크기 설정
if grep -qE '^[#[:space:]]*SystemMaxUse=' "$JOURNALD_CONF"; then
    sed -i -E 's|^[#[:space:]]*SystemMaxUse=.*|SystemMaxUse=12M|' "$JOURNALD_CONF"
else
    sed -i '/^\[Journal\]/a SystemMaxUse=12M' "$JOURNALD_CONF"
fi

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
systemctl restart systemd-journald

systemctl stop eslap-config
systemctl stop nginx

rm -rf /usr/lib/4seils

apt-get install -y nginx libpam0g-dev sshpass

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

rm -f eslap-config.tgz
rm -rf /tmp/4seils

systemctl stop eslap-cam.service
systemctl disable eslap-cam.service

systemctl disable unattended-upgrades
systemctl stop unattended-upgrades