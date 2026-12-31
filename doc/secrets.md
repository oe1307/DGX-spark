# DGX Spark のシークレット管理

DGX Spark 本体で、Ansible を実行する一般ユーザーとしてリポジトリのルートから操作する。
スクリプト全体を sudo で実行すると、ユーザーの鍵を参照できない。

## 初期設定

```bash
bash script/bootstrap.sh
```

Ubuntu 24.04 ARM64 で age、Ansible、curl と CA 証明書を導入する。
SOPS がない場合は v3.13.3 の ARM64 バイナリの SHA-256 を確認してインストールする。
既存の SOPS を使う場合は `encrypt --filename-override` と `decrypt --extract` が必要。

ツールが揃っている場合は `bash script/secrets.sh init` だけでも初期化できる。
初回は age 秘密鍵を作成し、公開鍵を .sops.yaml.example に差し込んで .sops.yaml を生成する。
既存の鍵と設定は上書きしない。単一の age 鍵を使う構成で、設定とテンプレートが一致しない場合は登録を中止する。

**秘密鍵はリポジトリ外の安全な場所にもバックアップする。**
既定の保存先は `~/.config/sops/age/keys.txt`。XDG_CONFIG_HOME を設定している場合は
その配下の `sops/age/keys.txt` を使う。別の鍵を使う場合は全手順で
`SOPS_AGE_KEY_FILE` にリポジトリ外の絶対パスを指定する。
再構築時は bootstrap の前に元の秘密鍵を復元する。公開鍵だけでは復号できない。

## Tailscale の初回登録

[Tailscale の Keys 画面](https://console.tailscale.com/admin/settings/keys) で
Reusable と Ephemeral をオフにして短期間有効なキーを発行する。

```bash
bash script/secrets.sh set-tailscale
bash script/secrets.sh run-tailscale
sudo tailscale status
```

最初のコマンドの入力欄にキーを貼り付ける。入力は表示されない。
平文を標準入力で SOPS に渡し、暗号化に成功した場合だけ secret/tailscale.enc.yaml を置き換える。
`run-tailscale` は Tailscale がログインを必要とする場合（`NeedsLogin`）だけ、
一般ユーザー権限で SOPS から `TS_AUTHKEY` を取り出し、`tailscale up` の標準入力に渡す。
接続済み・停止中・端末承認待ちの場合は復号も再登録もしない。
復号タスクで失敗した場合は、暗号化ファイルの有無と age 秘密鍵の保存先を確認する。
BECOME password には sudo パスワードを入力する。端末承認を有効にしている場合は管理画面も確認する。

使い捨てキーは登録後に失効する。再登録時は新しいキーで上記の手順を繰り返す。
接続済みの端末の通常の構成管理では秘密鍵も認証キーも不要。

```bash
(cd ansible && ansible-playbook site.yaml --tags tailscale -K)
```

## Git と他サービスでの利用

Git で共有する場合は、公開鍵を含む .sops.yaml と必要な暗号化ファイルだけを追加する。
使い捨てキーを登録後にコミットする必要はない。
.gitignore はファイル名で判定するため、追加前に暗号化状態も確認する。

```bash
sops filestatus secret/tailscale.enc.yaml
git add .sops.yaml secret/tailscale.enc.yaml
```

他サービスでも同じ設定を使える。例えば `sops edit secret/litellm.enc.yaml` で
環境変数名と値をトップレベルに保存し、`sops exec-env secret/litellm.enc.yaml 'コマンド'`
でそのサービスにだけ渡す。秘密鍵や平文ファイルは Git に追加しない。
