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

固定 IP アドレスの反映を最大 30 秒待つ。タイムアウトした場合は、ターミナル B に進まず、デバイス名と LAN ケーブルの接続を確認する。

```sh
networksetup -listnetworkserviceorder &&
printf 'Service name > ' &&
read -r SERVICE &&
printf 'Device name > ' &&
read -r NIC &&
DNSMASQ="$(brew --prefix dnsmasq)/sbin/dnsmasq" &&
networksetup -getinfo "$SERVICE" > "$ROOT/network-before.txt" &&
sudo ipconfig set "$NIC" MANUAL 192.168.99.1 255.255.255.0 &&
(
  remaining=30
  until [ "$(ipconfig getifaddr "$NIC" 2>/dev/null)" = "192.168.99.1" ]; do
    if [ "$remaining" -eq 0 ]; then
      echo "タイムアウト: $NIC に 192.168.99.1 が反映されませんでした。デバイス名と LAN 接続を確認してください。" >&2
      exit 1
    fi
    sleep 1
    remaining=$((remaining - 1))
  done
) &&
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
   - `MAC:XXXXXXXXXXXX-IPv4 Network Configuration` が表示されない場合は、以下の操作を行ってから手順 5 に進む
     1. Save & Exit → Save Changes and Reset を選択し、設定を保存して再起動する
     2. 再起動直後から `Del` または `Esc` キーを押し続けて、再び UEFI 設定画面に入る
     3. Advanced タブを開き、IPv4 の項目が表示されていることを確認する
5. MAC:XXXXXXXXXXXX-IPv4 Network Configuration を開く
6. Enable DHCP → Enabled に設定する
7. Save Changes and Exit を選択し、`Enter` キーを押す
8. Save & Exit → Save Changes and Reset を選択し、再起動する
9. 再起動直後から `Del` または `Esc` キーを押し続けて再び UEFI 設定画面に入る
10. Save & Exit → Boot Override から UEFI: PXE IPv4 Realtek PCIe 10 GBE Family Controller を選択し、`Enter` キーを押す

## 5. リカバリーを実行する

1. GRUB メニューで `DGX Spark Recovery - ERASES INTERNAL SSD` を選択し、`Enter` キーを押す
2. リカバリー画面が表示されるまで待つ
3. Welcome 画面で `Enter` キーを押す
4. 警告画面で `START RECOVERY` を選択する
5. リカバリーが完了するまで待つ
6. 工場出荷状態への復元が完了したことを確認する

## 6. 設定を戻す

1. A と B をそれぞれ `Ctrl+C` で停止してから LAN ケーブルを外す
2. DGX Spark を再起動し、起動直後から Del または Esc キーを押し続けて UEFI 設定画面に入る
3. DGX Spark の UEFI 設定を戻す
   - Security > Secure Boot > Secure Boot → Enabled
   - Advanced > Network Stack Configuration > IPv4 PXE Support → Disabled
   - Advanced > Network Stack Configuration > Network Stack → Disabled
   - Boot > Boot Option Priorities > Boot Option #1 → ubuntu（内蔵 SSD）
   - 既に Network Stack が Disabled の場合、IPv4 PXE Support の設定は不要
4. Save & Exit → Save Changes and Reset を選択する
5. 内蔵 SSD から起動し、初期セットアップ画面が表示されることを確認する
6. Mac を再起動し、ネットワーク設定を元に戻す
7. 作業ディレクトリを削除する

```sh
command rm -rf /private/tmp/dgx-pxe.*
```
