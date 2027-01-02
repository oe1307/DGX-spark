# Factory Reset

参考: https://docs.nvidia.com/dgx/dgx-spark/pxe.html

## 1. OS Install

```sh
brew install dnsmasq &&
open https://www.nvidia.com/en-us/drivers/dgx-spark-recovery-software/ &&
ROOT=$(mktemp -d /private/tmp/dgx-pxe.XXXXXXXX) &&
mkdir -p "$ROOT"/{http/fastos,tftp/fastos,tftp/grub,extract} &&
IMG="$ROOT/http/fastos/usb.customer.tar.gz" &&
printf 'NVIDIA download URL > ' &&
read -r URL &&
curl -fL --proto '=https' "$URL" -o "$IMG" &&
tar -xzf "$IMG" -C "$ROOT/extract" &&
cp "$ROOT"/extract/usbimg.customer/usb/{vmlinuz,initrd} "$ROOT/tftp/fastos/" &&
curl -fL https://ports.ubuntu.com/ubuntu-ports/dists/jammy/main/uefi/grub2-arm64/current/grubnetaa64.efi.signed \
  -o "$ROOT/tftp/grubnetaa64.efi.signed" &&
cat > "$ROOT/tftp/grub/grub.cfg" <<'GRUB' &&
set timeout=-1
menuentry "DGX Spark Recovery - ERASES INTERNAL SSD" {
    linux /fastos/vmlinuz nouveau.modeset=0 console=tty0 console=ttyS0,921600 sbsa_gwdt.action=1 pxeinstall=true fastos_usbimg_url=http://192.168.99.1:8080/fastos/usb.customer.tar.gz ip=dhcp
    initrd /fastos/initrd
}
GRUB
chmod 711 "$ROOT" &&
chmod -R a+rX "$ROOT/tftp"
```

## 2. Set DHSP

Spark の RJ45 ポートと Mac を LAN ケーブルで直接つなぐ

```sh
networksetup -listnetworkserviceorder
```

```sh
networksetup -listnetworkserviceorder &&
printf 'Service name > ' &&
read -r SERVICE &&
printf 'Device name > ' &&
read -r NIC &&
DNSMASQ="$(brew --prefix dnsmasq)/sbin/dnsmasq" &&
networksetup -getinfo "$SERVICE" > "$ROOT/network-before.txt" &&
sudo ipconfig set "$NIC" MANUAL 192.168.99.1 255.255.255.0 &&
[[ "$(ipconfig getifaddr "$NIC")" == 192.168.99.1 ]] &&
cat > "$ROOT/pxe.conf" <<EOF &&
port=0
interface=$NIC
bind-interfaces
dhcp-range=192.168.99.2,192.168.99.10,255.255.255.0,1h
dhcp-option=3
dhcp-option=6
dhcp-boot=grubnetaa64.efi.signed,,192.168.99.1
dhcp-leasefile=$ROOT/leases
enable-tftp
tftp-root=$ROOT/tftp
log-dhcp
EOF
echo "$ROOT" &&
sudo "$DNSMASQ" --no-daemon -C "$ROOT/pxe.conf"
```

ターミナル A はそのまま開いておく

## 3. HTTP サーバーを起動する

**ターミナル B** で以下を実行する

```sh
printf 'ROOT path > ' &&
read -r ROOT &&
caffeinate -i python3 -m http.server 8080 --bind 192.168.99.1 --directory "$ROOT/http"
```

## 4. DGX Spark を PXE 起動する

1. DGX Spark を再起動し、起動直後から `Del` または `Esc` キーを押し続けて UEFI 設定画面に入る
2. Security → Secure Boot を Disabled に設定する
3. Advanced → Network Stack Configuration を開き、以下の項目を設定する
   - Network Stack → Enabled
   - IPv4 PXE Support → Enabled
4. `Esc` キーを押して Advanced に戻る
5. MAC:XXXXXXXXXXXX-IPv4 Network Configuration を開く
6. Enable DHCP → Enabled に設定する
7. Save Changes and Exit を選択し、`Enter` キーを押す
8. Save & Exit → Save Changes and Reset を選択し、再起動する
9. 再起動直後から `Del` または `Esc` キーを押し続けて再び UEFI 設定画面に入る
10. Save & Exit → Boot Override から UEFI: PXE IPv4 Realtek PCIe 10 GBE Family Controller を選択し、`Enter` キーを押す

## 5. 設定を戻す

- A と B をそれぞれ Ctrl+C で停止してから LAN ケーブルを外す。Spark の UEFI で Secure Boot、PXE、起動順を確認し、元の設定に戻す。内蔵 SSD から起動して初期セットアップを行う。
- A で次を実行する。以下は元が DHCP の場合のみ実行する。手入力だった場合は代わりに `sudo ipconfig set "$NIC" MANUAL 元のIP 元のマスク` で戻し、再起動後に保存済みの設定と照合する。

```sh
cat "$ROOT/network-before.txt"
sudo ipconfig set "$NIC" DHCP
networksetup -getinfo "$SERVICE"
```

作業ディレクトリが不要になったら、A で `open "$ROOT"` を実行して対象を確認し、Finder で該当の一時フォルダだけを削除する。バックアップは復元確認まで保持する。

SSH のホスト鍵が変わった場合は、Spark 本体で `ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub` を実行する。接続先と新しい指紋を照合してから Mac で該当ホストだけを `ssh-keygen -R spark-abcd.local` で更新し、再接続する。初期設定後に `nvidia-smi` と `lsblk` で GPU と SSD を確認する。
