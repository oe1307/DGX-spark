# Factory Reset

参考: https://docs.nvidia.com/dgx/dgx-spark/pxe.html

> [!WARNING]
> 工場出荷状態への復元で内蔵 SSD のデータが消去される。必要なデータを別の機器にバックアップし、外付けストレージを取り外しておく。

## 検証環境

| 項目 | 内容 |
|---|---|
| 検証日 | 2027年1月2日 |
| 対象機器 | NVIDIA DGX Spark |
| リカバリーイメージ | FastOS 1.155.49 |
| PXE サーバー | macOS（dnsmasq、Python 3） |
| 接続 | Mac の USB LAN アダプタと DGX Spark の RJ45 ポートを直接接続 |

実機では `Restore Image` までの進行を確認した。内蔵 SSD 単独での起動と初期セットアップ画面の表示は未確認。

## 1. リカバリーイメージと GRUB を準備する

Mac の **ターミナル A** で実行する。NVIDIA のダウンロードページからリカバリーイメージの URL を取得して入力する。

FastOS 1.155.49 では `noui` を指定すると、復元前に `/init_pxe_pre` がイメージを取得・展開する。この処理には `fastos_usbimg_url` と `static_ip` が必要。UEFI の PXE 起動には DHCP を使い、起動後のイメージ取得には DHCP 配布範囲外の固定 IP（DGX Spark は `192.168.99.20`、Mac は `192.168.99.1`）を使う。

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
    linux /fastos/vmlinuz nouveau.modeset=0 console=tty0 sbsa_gwdt.action=1 noui pxeinstall=true fastos_usbimg_url=http://192.168.99.1:8080/fastos/usb.customer.tar.gz ip=dhcp static_ip=192.168.99.20:255.255.255.0:192.168.99.1
    initrd /fastos/initrd
}
GRUB
chmod 711 "$ROOT" &&
chmod -R a+rX "$ROOT/tftp"
```

## 2. DHCP・TFTP サーバーを起動する

LAN ケーブルを直結し、同じターミナル A で実行する。一覧から USB LAN アダプタのサービス名と対応するデバイス名を入力する。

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

Mac の **ターミナル B** で実行し、A に表示された作業ディレクトリの絶対パス（`/private/tmp/dgx-pxe.` で始まるパス）を入力する。復元が終わるまで両方のターミナルを開いたままにする。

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

> [!WARNING]
> `noui` を指定しているため、GRUB で復元項目を選んで **Enter を押すと追加の確認なしに内蔵 SSD の消去が始まる可能性がある**。通信や展開だけを確認する場合は、Enter を押さずに [Troubleshooting](#troubleshooting) に進む。

1. GRUB で `DGX Spark Recovery - ERASES INTERNAL SSD` を選択し、`Enter` を押す。
2. 復元中は電源と LAN ケーブルを接続したまま、以下のログを確認する。ファームウェア更新中も電源を切らない。
3. 完了後に自動で再起動して GRUB に戻った場合は、復元項目を再度選択しない。

### 復元ログの確認

- [ ] `Download FastOS image` でダウンロードが完了した。
- [ ] `Extract FastOS image` で展開が完了した。
- [ ] `Restore EFI` で `efi.tar.xz` の復元に成功した。
- [ ] `Restore Image` で OS イメージの書き込みが完了した。
- [ ] 復元ログに `0 bytes copied`、`No such file or directory`、`nonexistent directory` などのエラーがない。

`Recovery Completed` と表示されても、EFI の復元や OS の書き込みが失敗した事例がある。エラーがあればログを保存し、作業ディレクトリを残して [Troubleshooting](#troubleshooting) に進む。

## 6. 設定を戻して起動を確認する

1. 復元とファームウェア更新の終了を確認し、ターミナル A・B をそれぞれ `Ctrl+C` で停止して LAN ケーブルを外す。
2. 自動再起動時、または画面の案内に従って再起動した直後から、本体に接続したキーボードの `Del` または `Esc` を押し続けて UEFI 設定画面に入る。
3. DGX Spark の UEFI 設定を戻す
   - Security > Secure Boot > Secure Boot → Enabled
   - Advanced > Network Stack Configuration > IPv4 PXE Support → Disabled
   - Advanced > Network Stack Configuration > Network Stack → Disabled
   - Boot > Boot Option Priorities > Boot Option #1 → ubuntu（内蔵 SSD）
   - 既に Network Stack が Disabled の場合、IPv4 PXE Support の設定は不要
4. Save & Exit → Save Changes and Reset を選択する

- [ ] PXE サーバーに接続せず、内蔵 SSD 単独で起動できた。
- [ ] 以前のユーザーのログイン画面ではなく、初期セットアップ画面が表示された。

両方を確認したら、Mac のターミナル A で `echo "$ROOT"` の出力が今回の作業ディレクトリであることを確認し、そのディレクトリだけを削除する。Mac を再起動してネットワーク設定を元に戻す。

## Troubleshooting

### DHCP・TFTP・HTTP の確認

| 確認箇所 | 正常時の目安 |
|---|---|
| ターミナル A（DHCP） | DGX Spark の MAC アドレスに対して `DHCPACK` が出る。 |
| ターミナル A（TFTP） | `grubnetaa64.efi.signed` と `grub/grub.cfg`、項目の起動後に `fastos/vmlinuz` と `fastos/initrd` の送信完了を示す `sent` が出る。 |
| ターミナル B（HTTP） | 取得開始時に `192.168.99.20` からの `GET /fastos/usb.customer.tar.gz` に対して `200` が出る。 |

Mac の別のターミナルで以下を実行し、`200 OK` とファイルサイズを確認する。Mac 自身からの `HEAD` 成功だけでは DGX Spark からの取得は確認できない。

```sh
curl -I --max-time 5 http://192.168.99.1:8080/fastos/usb.customer.tar.gz
```

### 復元前にダウンロードと展開だけを試す

1. 手順 4 で PXE 起動し、GRUB の復元項目にカーソルを合わせて `e` を押す。
2. `linux` 行の `noui` の直前に `usb.shell` と半角スペースを追加する。以下の並びを確認してから `Ctrl+X` で起動する。この編集は今回の起動にだけ適用される。

   ```text
   sbsa_gwdt.action=1 usb.shell noui pxeinstall=true
   ```

3. DGX Spark の診断用シェル（`#`）で以下を実行する。起動直後は LAN ドライバーが読み込まれておらず、`lo` だけが見える場合がある。

   ```sh
   cat /proc/cmdline
   echo "$pxeinstall"
   echo "$static_ip"
   echo "$fastos_usbimg_url"
   ```

4. `usb.shell` があり、変数の値が順に `true`、`192.168.99.20:255.255.255.0:192.168.99.1`、`http://192.168.99.1:8080/fastos/usb.customer.tar.gz` であることを確認する。以下でネットワーク設定、取得、展開だけを行う。**診断中に `/init_mount` や `/init_restore` を実行しない。**

   ```sh
   /init_pxe_pre
   ip addr
   ls -l /mnt/usb/
   ```

5. `eth0` に `192.168.99.20/24` が設定され、`/mnt/usb/` に `efi.tar.xz`、`fastos.partaa`、`fastos.partab` がすべて 0 バイトより大きいサイズで存在することを確認する。取得・展開エラーやファイルの欠落があれば本番の復元に進まない。
6. 診断後は診断用シェルから再起動する。本番の復元を行う場合だけ手順 4 から再度 PXE 起動し、`usb.shell` を追加せずに手順 5 に進む。イメージは再度ダウンロードされる。
