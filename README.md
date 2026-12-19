# GBDriverCLI

ゲームボーイ用サウンドドライバと、FamiDriverCLIのMML記法を参考にしたC++製コンパイラです。
MMLからGBS音楽ファイルを生成します。明示指定でMBC5のゲームボーイROMも出力できます。

## ビルド

リポジトリ直下で実行します。

```powershell
.\build.ps1
```

指定のVisual Studio 2026 / MSBuild（v145、C++20）でビルドします。
内蔵プレイヤーは構築済みWSL / UbuntuのRGBDSで生成し、exeのリソースへ埋め込みます。
コンパイラの実行時にはWSLやRGBDSは不要です。

```powershell
# 構成変更
.\build.ps1 -Configuration Debug
.\build.ps1 -Platform x64
```

既定は配布用と同じ32bit構成で、出力先は`bin/Win32/Release/gbdrvc.exe`です。
`-Platform x64`の64bit構成は`bin/x64/Release/gbdrvc.exe`に出力します（配布・テストには使いません）。

## MMLをコンパイルする

```powershell
.\bin\Win32\Release\gbdrvc.exe .\examples\demo.mml
```

既定では`examples/demo.gbs`を生成します。GBS対応プレイヤーで再生してください。
最も小さいMusic番号を先頭曲にし、複数曲はプレイヤーの選曲機能で切り替えできます。
タイトル・作曲者・著作権はGBSヘッダへ格納します。

```powershell
# 出力名を指定（GBS）
.\bin\Win32\Release\gbdrvc.exe .\examples\demo.mml -o .\Driver\build\song.gbs

# 演奏画面（DSP）付きのROMとBGB用シンボルを出力
.\bin\Win32\Release\gbdrvc.exe .\examples\demo.mml -g

# ゲーム組み込み用の曲データ
.\bin\Win32\Release\gbdrvc.exe .\examples\demo.mml -r

# RGBDS用データ
.\bin\Win32\Release\gbdrvc.exe .\examples\demo.mml -a
```

- [MMLの書き方・コマンド・ファミコン版との差分](Compiler/README.md)
- [GBドライバの使い方・処理負荷](Driver/README.md)
- [GBドライバのバイナリ仕様](Driver/SPEC.md)
- [4音源のMMLサンプル](examples/demo.mml)
- [波形切り替え確認用MML](examples/wave-switch.mml)
- [ソフトウェア／ハードウェア複合エンベロープのMML](examples/hardware-envelope.mml)
- [GBMC等の調査と波形切り替え改善](Driver/wave-switch-notes.md)

GBS出力は標準のVBlank更新に対応しています。曲データはROMバンク1から16 KiBごとのバンクに置き、ドライバがバンクを切り替えて読みます。
1曲が複数バンクにまたがってもよく、全体で255バンク（約4 MiB）まで入ります。
初代GBとカラーGBの通常速度を想定し、実機での聴感確認は今後の課題です。

## 検証

ビルド後、この環境のPython 3.14で実行できます。
エミュレータ検証には`Driver/.tools/test-python`のPyBoy 2.6.1とnumpy 2.5.5（Python 3.14用）を使います。

```powershell
$python = (& py -3.14 -c "import sys; print(sys.executable)")
& $python .\Compiler\tests\test_compiler.py
.\Driver\build.ps1 -Target @('all', 'test-rom', 'smoke')
& $python .\Driver\tests\test_driver.py
```

コンパイラの42テストには異常系・文字コード・単独exe実行に加え、
生成したROMのDMG/CGBでの各1,000フレーム再生と曲切り替えを含みます。
GBSはlibgmeで実際に再生し、曲選択・再初期化・4音源の発音・音程・メタデータ・複合エンベロープの増加／減衰を検証します。
この環境ではMSYS2のlibgmeを自動検出します。別の場所にある場合は`GME_LIBRARY`へライブラリのパスを指定してください。
libgmeが見つからない環境ではGBSの実再生テストのみスキップします。コンパイラの実行時にlibgmeは不要です。
ドライバ側は112項目とデモ連続再生を検証します。
ソースの既存文字コードを保持し、追加テキストはUTF-8・CRLFで保存しています。
