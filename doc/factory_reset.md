# Mac と Ethernet 直結で DGX Spark を工場出荷状態に戻す

NVIDIA DGX Spark Founders Edition 用。Mac から PXE で公式リカバリー環境を起動し、OS とファームウェアを復元する。USB メモリは不要。Mac は DHCP・TFTP・HTTP を担当し、Spark 本体では有線キーボードとディスプレイで UEFI と復旧画面を操作する。

> [!WARNING]
> **内蔵 SSD の全データが消える。** GRUB で復旧を選ぶ前にバックアップを確認する。選択後に再確認が出るとは限らない。OEM 機にはメーカー指定のイメージを使う。

[NVIDIA の PXE 手順](https://docs.nvidia.com/dgx/dgx-spark/pxe.html) を macOS 用に構成した例。実機未検証。以下は Mac の zsh で、特記のない限り同じターミナル A で実行する。エラーが出たらその段階で止める。

## 1. SSH が使えるうちに退避する

現在の SSH 接続先に置き換える。直結に切り替えると既存の SSH 接続が切れる場合がある。

```sh
SPARK='user@spark-abcd.local'
ssh "$SPARK" 'hostname; ip -br link; lsblk -o NAME,SIZE,MODEL,MOUNTPOINTS; df -h'
ssh "$SPARK" 'docker volume ls; docker ps --format "{{.Names}}"'
df -h "$HOME"
```

本体名・SSD・有線 NIC の MAC アドレスを控える。PostgreSQL はダンプを取得し、Open WebUI のデータ、Docker ボリューム、未 push の変更、SOPS の復号に必要な age 鍵なども確認する。ホームのコピーだけでは Docker の永続データは退避できない。

必要なファイルを Mac にコピーする例。両端に rsync が必要。コピー元と容量を確認してから実行する。

```sh
BACKUP=$(mktemp -d "$HOME/spark-backup.XXXXXXXX")
rsync -anv "$SPARK:./" "$BACKUP/"
rsync -a --progress "$SPARK:./" "$BACKUP/"
```

コピーの終了ステータスと主要ファイルの内容、DB ダンプの復元可否を確認する。バックアップ先を以下の配信ディレクトリに入れない。

## 2. Mac で配信ファイルを準備する

Homebrew と Python 3 を使用する。Mac のインターネット接続は Wi-Fi で確保する。

```sh
brew install dnsmasq
python3 --version
networksetup -listnetworkserviceorder
open https://www.nvidia.com/en-us/drivers/dgx-spark-recovery-software/
```

「Download Now」のリンク先をコピーして次の入力欄に貼る。ブラウザで取得済みの場合は curl の代わりに元の tar.gz を同じ配置先にコピーする。公開チェックサムがある場合は照合する。

```sh
ROOT=$(mktemp -d /private/tmp/dgx-pxe.XXXXXXXX)
echo "$ROOT"
mkdir -p "$ROOT"/{http/fastos,tftp/fastos,tftp/grub,extract}
IMG="$ROOT/http/fastos/usb.customer.tar.gz"
printf 'NVIDIA download URL > '
read -r URL
curl -fL --proto '=https' "$URL" -o "$IMG"
shasum -a 256 "$IMG"
```

配信するアーカイブは圧縮したまま残す。起動用の 2 ファイルと ARM64 版 GRUB を TFTP に置く。

```sh
tar -xzf "$IMG" -C "$ROOT/extract"
cp "$ROOT"/extract/usbimg.customer/usb/{vmlinuz,initrd} "$ROOT/tftp/fastos/"
curl -fL https://ports.ubuntu.com/ubuntu-ports/dists/jammy/main/uefi/grub2-arm64/current/grubnetaa64.efi.signed \
  -o "$ROOT/tftp/grubnetaa64.efi.signed"
ls -lh "$ROOT/tftp/fastos/" "$ROOT/tftp/grubnetaa64.efi.signed"
```

ファイルが見つからない場合は `tar -tzf "$IMG" | grep -E '/(vmlinuz|initrd)$'` で構成を確認する。異なるバージョンのファイルを混ぜない。

公式例の `noui` を省き、固定 IP 指定を使わず DHCP で取得する。HTTP は管理者権限が不要な 8080 番を使う。GRUB は手動選択まで待機する。

```sh
cat > "$ROOT/tftp/grub/grub.cfg" <<'GRUB'
set timeout=-1
menuentry "DGX Spark Recovery - ERASES INTERNAL SSD" {
    linux /fastos/vmlinuz nouveau.modeset=0 console=tty0 console=ttyS0,921600 sbsa_gwdt.action=1 pxeinstall=true fastos_usbimg_url=http://192.168.99.1:8080/fastos/usb.customer.tar.gz ip=dhcp
    initrd /fastos/initrd
}
GRUB
chmod 711 "$ROOT"
chmod -R a+rX "$ROOT/tftp"
```

## 3. 専用の有線ポートだけに DHCP を設定する

Spark の RJ45 ポートと Mac を LAN ケーブルで直接つなぐ。**社内 LAN やルーターにはつながない。** Mac のインターネット共有はオフにする。Wi-Fi や VPN が 192.168.99.0/24 を使用している場合は先に競合を解消する。

`networksetup -listnetworkserviceorder` の同じ項目からサービス名と Device を転記する。下記は例。変更前の設定を保存する。

```sh
SERVICE='USB 10/100/1000 LAN'
NIC=en7
networksetup -getinfo "$SERVICE" | tee "$ROOT/network-before.txt"
ifconfig "$NIC"
```

抜き差しで対象ポートを確認する。元の設定が手入力の場合はルーターやマスクも控える。

```sh
sudo ipconfig set "$NIC" MANUAL 192.168.99.1 255.255.255.0
ipconfig getifaddr "$NIC"
```

この IP は一時設定。接続し直した場合は再確認する。出力が `192.168.99.1` になったことを確認する。次の設定では DNS を停止し、指定したポートに限定して一時的に DHCP と TFTP を提供する。

```sh
DNSMASQ="$(brew --prefix dnsmasq)/sbin/dnsmasq"
cat > "$ROOT/pxe.conf" <<EOF
port=0
interface=$NIC
bind-interfaces
dhcp-range=192.168.99.2,192.168.99.10,255.255.255.0,1h
dhcp-option=3
dhcp-option=6
dhcp-boot=grubnetaa64.efi.signed,,$(ipconfig getifaddr "$NIC")
dhcp-leasefile=$ROOT/leases
enable-tftp
tftp-root=$ROOT/tftp
log-dhcp
EOF
"$DNSMASQ" --version
sudo "$DNSMASQ" --test -C "$ROOT/pxe.conf"
echo "$ROOT"
```

DHCP と TFTP がビルドに含まれ、構文チェックが成功したら起動する。ターミナル A はそのまま開いておく。

```sh
sudo "$DNSMASQ" --no-daemon -C "$ROOT/pxe.conf"
```

## 4. HTTP を起動して転送を確認する

**ターミナル B** で ROOT を A に表示された実際のパスに置き換える。復旧完了まで Mac を電源に接続し、ふたを閉じない。

```sh
ROOT='/private/tmp/dgx-pxe.XXXXXXXX'
caffeinate -i python3 -m http.server 8080 --bind 192.168.99.1 --directory "$ROOT/http"
```

**ターミナル C** で HTTP の 200 OK と Content-Length、TFTP のメニュー内容を確認する。Mac 内での確認なので、実際の有線通信は次の起動ログでも確認する。

```sh
curl -fI http://192.168.99.1:8080/fastos/usb.customer.tar.gz
curl -f tftp://192.168.99.1/grub/grub.cfg
```

curl が TFTP 非対応なら `tftp 192.168.99.1` を起動し、`get grub/grub.cfg /tmp/dgx-grub-check.cfg`、`quit` の順に入力して取得内容を確認する。

## 5. Spark を一度だけ PXE 起動する

1. 退避済みの外付けストレージを外し、ディスプレイと有線 USB キーボードを Spark に直接つなぐ。電源を安定させる。
2. SSH がまだ使える場合は Mac の別ターミナルで `ssh -t user@spark-abcd.local 'sudo systemctl reboot --firmware-setup'` を実際の接続先で実行する。未対応なら本体で再起動し、起動直後から Esc または Del を押す。Mac 配列では Esc を使う。
3. UEFI で元の設定を記録する。公式手順に従い、GRUB を信頼済みとして登録するか、隔離した直結環境で一時的に Security → Secure Boot を Disabled にする。
4. Advanced → Network Stack Configuration で Network Stack と IPv4 PXE を有効にする。Advanced の NIC 設定でも控えた MAC アドレスの有線ポートを選び、IPv4 PXE を有効にする。
5. Save & Exit で保存して再起動し、UEFI の起動メニューから該当 NIC の IPv4 PXE を一度だけ選ぶ。SSD より常時優先させない。
6. A に DHCP の割り当てと TFTP の転送が出て、GRUB が表示されることを確認する。**ここが消去前の最終確認。** 対象とバックアップに問題がなければ復旧メニューを選び Enter。警告画面が出たら内容を確認し、続行する場合だけ START RECOVERY を選ぶ。
7. B に `GET /fastos/usb.customer.tar.gz` が記録される。転送開始だけで完了と判断せず、本体に復旧完了が表示されるまで電源・ケーブル・配信を維持する。完了後は画面の指示で再起動する。

## 6. 設定を戻す

- A と B をそれぞれ Ctrl+C で停止してから LAN ケーブルを外す。Spark の UEFI で Secure Boot、PXE、起動順を確認し、元の設定に戻す。内蔵 SSD から起動して初期セットアップを行う。
- A で次を実行する。以下は元が DHCP の場合のみ実行する。手入力だった場合は代わりに `sudo ipconfig set "$NIC" MANUAL 元のIP 元のマスク` で戻し、再起動後に保存済みの設定と照合する。

```sh
cat "$ROOT/network-before.txt"
sudo ipconfig set "$NIC" DHCP
networksetup -getinfo "$SERVICE"
```

作業ディレクトリが不要になったら、A で `open "$ROOT"` を実行して対象を確認し、Finder で該当の一時フォルダだけを削除する。バックアップは復元確認まで保持する。

SSH のホスト鍵が変わった場合は、Spark 本体で `ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub` を実行する。接続先と新しい指紋を照合してから Mac で該当ホストだけを `ssh-keygen -R spark-abcd.local` で更新し、再接続する。初期設定後に `nvidia-smi` と `lsblk` で GPU と SSD を確認する。

## 起動しないとき

| 症状 | 確認する箇所 |
| --- | --- |
| DHCP のログが出ない | ケーブル、NIC の MAC アドレス、IPv4 PXE、Mac の Device 名を確認する。別ターミナルで `sudo tcpdump -ni en7 'udp port 67 or udp port 68 or udp port 69'` を実際のポート名で実行する。 |
| ポートが使用中 | インターネット共有や既存の dnsmasq を確認する。既存サービスを無断で停止しない。 |
| TFTP が失敗する | A の要求パス、ファイルの読み取り権限、macOS の受信許可を確認する。GRUB プロンプトなら `configfile (tftp,192.168.99.1)/grub/grub.cfg` を試す。 |
| HTTP に到達しない | 再度の DHCP 取得、B の待受アドレス、8080 番の受信許可と URL を確認する。ファイアウォール全体は無効にしない。 |
| 起動引数やファイル構成が異なる | 使用中のイメージと公式手順を照合する。書き込み開始後は電源を切らず、エラーを記録する。 |

## 公式資料

- [PXE Boot Setup — PXE Server Configuration for Recovery Media](https://docs.nvidia.com/dgx/dgx-spark/pxe.html)
- [UEFI Settings](https://docs.nvidia.com/dgx/dgx-spark/uefi-settings.html)
- [System Recovery](https://docs.nvidia.com/dgx/dgx-spark/system-recovery.html)
- [DGX Spark System Recovery Image](https://www.nvidia.com/en-us/drivers/dgx-spark-recovery-software/)
