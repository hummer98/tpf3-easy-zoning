# Easy Zoning (Transport Fever 3)

[日本語は下にあります](#日本語)

**What this mod does:** zones a town into residential (R), commercial (C),
industrial (I) and no-build (N) areas, so each kind of building grows where
you want it. Click a place in a town and set the size to zone the area
around it; you can also draw zones yourself.

## FAQ

**Nothing is removed. Is it broken?** Removal happens only while time is
running, and can take about half a minute. While the game is paused,
buildings in no-build zones and buildings of the wrong use are not removed;
let time run and they are.

**Can I change a zone's type?** Yes, between residential, commercial and
industrial: click the zone and pick the type in its window. Finished
buildings stay; "Replace now" in the same window removes those that do not
fit the new type. To change to or from a No building zone, delete the zone
and draw a new one.

**Can I add it to a game I am already playing?** Yes.

## How to use

- **Open it:** the Easy Zoning button (a town building) is at the top left
  of the screen, to the right of the Data Layers button. While its window is
  open, the map switches to the Towns Layer and shows the zones' colours;
  closing it brings back the view you had.
- **Auto zone:** press "Auto zone", click to set the center (within 35 m of
  a junction, it snaps to the junction), move the cursor to set the size of
  the square (100 to 2000 m from the center to an edge, in steps of 50 m)
  and click again. Above 800 m the preview is updated when the cursor stops
  for a moment. At a junction, the square turns with the road leaving it
  whose first stretch is longest, and is split along the streets. Anywhere
  else, the place you click is the center and a straight cross splits the
  square, in line with the nearest road within 35 m; its borders can run
  through the middle of buildings and lots. The areas are set automatically
  from how the existing buildings are spread: the square has four quarters,
  one commercial, one industrial and two residential. While you set the
  size, Ctrl rotates them by 90° and Shift swaps commercial and industrial.
  One auto zone per
  town; if the square has no commercial or no industrial building, no zone
  is made and the window says why. Right-click or Esc cancels.
- **Draw zones yourself:** pick Residential, Commercial, Industrial or No
  building, and "Drag" (a rectangle) or "Click points" (a polygon: click
  the corners, then the first corner again or double-click to close).
- **Edit a zone:** click it. Its window has "Remove" and, for an R, C or I
  zone, buttons to change its type between the three, and "Replace now":
  it removes the buildings in the zone that do not fit its type, finished
  ones included. They cannot be brought back. Buildings that fit a zone
  overlapping it, finished buildings where an N zone overlaps it, and
  finished buildings under Historic Preservation when you press it stay. Up
  to 4 buildings a second go, only while time is running. Drag a
  point to move it, right-click a point to delete it. Near an edge, a mark
  shows where a double-click adds a point; the point goes on the edge.
  Snapping to junctions and roads, for a point you drag or a corner you
  click when drawing, can be turned on or off.
- **What the zones do:** in R, C and I zones, buildings of the wrong use
  that start to go up after the zone was made are removed. In an N zone, all
  buildings that start to go up are. This includes those being built when
  the zone is drawn. Where R, C and I zones overlap, each of their uses may
  stay, whichever zone was drawn last: draw R and C over each other for a
  mixed quarter. So a zone drawn on top does not make that spot, say,
  industrial only; change the shape of the zone below instead. Overlaps in
  a game you already have work the same way. N always wins. Each town is
  looked at about every 24
  seconds of game time, so a building may be finished before it goes; where
  a town grows into a zone far from it, it can take some minutes. Finished
  buildings from before the zone was made (or last changed) stay until the
  town rebuilds them or you press "Replace now". When
  drawing an N zone you can also choose to remove the lots in it, finished
  buildings on them included (off by default): the streets along it are
  rebuilt without lots, each in its turn when no vehicle is on it. Tram
  tracks are never removed.
- **Coming from Town Zoning or Smart Zoning:** the first time Easy Zoning
  runs in a game that has zones of those mods, it asks once whether to add
  them as Easy Zoning zones. After adding, remove the other mod.

## Compatibility

- A game script keeps the zones in the save and does the removals; the
  window is a GUI script. No base file or recipe is replaced.
- An N zone's streets get an invisible street decoration
  (`easy_zoning_blocker`) that keeps the town from laying lots there.
- For the remote probe, the mod has read-only commands that report its
  state (see `docs/e2e.md`).
- No dependencies.
- Languages: English, Japanese, German, Dutch, Polish, Russian, French,
  Spanish, Italian, Brazilian Portuguese, Korean, Simplified Chinese and
  Traditional Chinese; all but English and Japanese are machine
  translations. Please tell me if something reads wrong.

## Install

- mod.io: <https://mod.io/g/transportfever3/m/easy-zoning>, or search the
  game's mod hub for "Easy Zoning".
- Manually: the game loads a local mod only from a folder named exactly
  `hummer_easy_zoning_1` inside
  `<Steam>/userdata/<your id>/3493540/local/mods/`.
  - From the release zip: create that folder and extract the zip **into** it
    (the zip has no top folder of its own).
  - From GitHub: `git clone https://github.com/hummer98/tpf3-easy-zoning
    hummer_easy_zoning_1` inside `local/mods/` (a different folder name
    will not load).
  - Then enable the mod in the game.

## Development

| File | Role |
|---|---|
| `content/easy_zoning/*.lua` | The logic, free of game globals so the tests run offline: geometry (`geom`), splitting the square along the streets (`split`), which use each part gets (`assign`, `make`), the checks on clicks and points (`input`), which building goes (`judge`), the look at the towns in turn that finds them (`patrol`), tram checks for rebuilt streets (`lanes`), the zones' state (`zones`), the migration (`migrate`) and the game script's work (`game`) |
| `content/easy_zoning/world.lua` | Every call into the game's API, each guarded with `pcall` |
| `content/game_mechanics/easy_zoning/` | The game script: loads and saves the state, runs `game.lua` |
| `content/gui/easy_zoning/` | The layer button, the window, the zone window, the migration dialog, the controller (what each click means), and the e2e mailbox for the probe |
| `content/infrastructure/edge_addons/` | The invisible street decoration of N zones |
| `content/remote_probe_ext.lua` | The commands for the remote probe ([docs/e2e.md](docs/e2e.md)) |
| `mod.json` | modId and revision |
| `VERSION` | The version (`MAJOR.MINOR.PATCH`); `mod.json`'s revision is MAJOR * 10000 + MINOR * 100 + PATCH |
| `CHANGELOG.md` | Changes per version ([Keep a Changelog](https://keepachangelog.com/en/1.1.0/)); new ones go under `## [Unreleased]` |
| `strings.json` | Texts, one block per language |
| `_metadata/modinfo.json` | Name, summary and description for the game's mod list and the in-game mod.io upload |
| `docs/modio_description.md` | Description for the mod.io web page |
| `docs/e2e.md` | The automated in-game tests and what the probe can read (Japanese) |
| `docs/release.md` | Versions and the release steps (Japanese) |

Tests run offline (no game needed):

```sh
luajit tests/run.lua
luajit tests/run_game.lua
TMPDIR=<scratch dir> python3 -m unittest discover -s tests
```

Set `TMPDIR` to a scratch directory for the Python tests and the tools
(they create temporary folders).

`python3 tools/package.py` runs the tests and builds
`dist/hummer_easy_zoning_1.zip` with only `mod.json`, `strings.json`,
`content/` and `_metadata/`. `python3 tools/stage.py` copies the mod into
the game's staging area for the in-game upload. Versions and releases:
[docs/release.md](docs/release.md).

## License

[MIT](LICENSE) © 2026 hummer

---

## 日本語

**Easy Zoning（Transport Fever 3）**

**この MOD がすること:** 町を住宅（R）・商業（C）・工業（I）・建設禁止（N）の区域に分け、建物を望む所に建たせます。町の中をクリックして大きさを決めると、周りを区域に分けます。区域は自分でも描けます。

### よくある質問

**撤去されません。壊れていますか？** 撤去は時間が進んでいる間だけ動き、30 秒ほどかかることがあります。一時停止中は、建設禁止の区域の建物も、用途に合わない建物も撤去されません。時間を進めると撤去されます。

**区域の種類を変えられますか？** 住宅・商業・工業の間は変えられます。区域をクリックして、区域のウィンドウで種類を選んでください。完成済みの建物は残ります。同じウィンドウの「いま置き換える」で、新しい種類に合わない建物を撤去できます。建設禁止に変えるとき・建設禁止から変えるときは、区域を削除して、描き直してください。

**遊んでいる途中のゲームに入れられますか？** 入れられます。

### 使い方

- **開き方:** Easy Zoning のボタン（町の建物の絵）は、画面の左上、データレイヤーのボタンの右にあります。ウィンドウが開いている間は、地図が町レイヤーに切り替わり、区域の色が出ます。閉じると、前に見ていた表示に戻ります。
- **自動配置:** 「自動配置」を押し、クリックで中心を決め（35 m 以内に交差点があれば、交差点が中心になります）、カーソルを動かして四角の大きさ（中心から辺まで 100〜2000 m、50 m 刻み）を決めて、もう一度クリックします。800 m を超える大きさでは、カーソルを止めるとプレビューが更新されます。交差点が中心のときは、四角の向きが、交差点から出る道路のうち最初の区間がいちばん長いものにそろい、道路に沿って 4 つに分けます。ほかの所では、クリックした場所を中心に、まっすぐな十字で 4 つに分けます。十字の向きは、35 m 以内のいちばん近い道路にそろいます。この場合、区域の境界が、建物や区画の途中を横切ることがあります。今ある建物の分布から、エリアを自動的に設定します。4 つの割合は、商業 1・工業 1・住宅 2 です。大きさを決めている間は、Ctrl で区分けを 90 度回転し、Shift で商業と工業を入れ替えられます。自動配置は町に 1 つで、四角の中に商業か工業の建物が無いときは作らず、理由をウィンドウに出します。右クリックか Esc で取り消します。
- **自分で描く:** 住宅・商業・工業・建設禁止のどれかと、「ドラッグで指定」（矩形）か「ポイントで指定」（多角形。角を順にクリックし、最初の角をもう一度クリックするかダブルクリックで閉じます）を選びます。
- **区域の編集:** 区域をクリックすると、区域のウィンドウに種類と「削除」が出ます。住宅・商業・工業の区域は、種類のボタンで、この 3 つの間で種類を変えられます。「いま置き換える」を押すと、区域の種類に合わない建物を、完成済みのものも含めて撤去します。元には戻せません。重なっている区域の種類に合う建物、建設禁止の区域と重なる所の完成済みの建物、押した時に外観保存が付いている完成済みの建物は残ります。撤去は 1 秒に 4 棟までで、時間が進んでいる間だけ動きます。点のドラッグで移動、点の右クリックで削除ができます。辺の近くにマウスを置くと印が出て、ダブルクリックでその位置に点を追加できます（点は辺の上に付きます）。点を動かすときと、ポイントで描くときの、交差点・道路へのスナップは入・切できます。
- **区域の働き:** 住宅・商業・工業の区域では、区域を作ったあとに建ち始めた、用途に合わない建物を撤去します。建設禁止の区域では、建ち始めた建物をすべて撤去します。どちらも、区域を描いたときに工事中だった建物を含みます。住宅・商業・工業の区域が重なった所では、描いた順に関係なく、重なっている区域のどの用途の建物も残ります。住宅と商業を重ねると、両方が建つ街区になります。上に描いて「ここだけ工業」にはできないので、下の区域の形を直してください。今あるセーブで重ねている所も同じ動きになります。建設禁止の区域は、重なっていても必ず優先されます。町ごとに、ゲームの時間で約 24 秒に 1 回調べるので、建ち終わってから撤去されることもあります。離れた町が区域まで伸びてきたときは、数分かかることがあります。区域を作る前（区域の形や種類を変えたときは、変える前）に完成していた建物は、町が建て替えるか、「いま置き換える」を押すまで残ります。建設禁止の区域を描くときに、区域の中の区画を、建ち終わった建物ごと消すことも選べます（初期設定は切）。面する道路を、車両がいないときに 1 本ずつ、区画なしで作り直します。トラムの線路は消しません。
- **Town Zoning・Smart Zoning からの移行:** それらの MOD の区域があるゲームで Easy Zoning が初めて動いたときに、Easy Zoning の区域として追加するかを 1 回だけ聞きます。追加のあとは、元の MOD を外してください。

### 互換性

- 区域はゲームスクリプトがセーブに持ち、撤去もゲームスクリプトがします。ウィンドウは GUI のスクリプトです。ゲームのファイルもレシピも置き換えません。
- 建設禁止の区域に面する道路には、町が区画を置かないようにする見えない道路の飾り（`easy_zoning_blocker`）を付けます。
- リモートプローブのために、MOD の状態を読むだけの命令があります（`docs/e2e.md`）。
- 必要な MOD はありません。
- 対応する言語: 英語・日本語・ドイツ語・オランダ語・ポーランド語・ロシア語・フランス語・スペイン語・イタリア語・ポルトガル語（ブラジル）・韓国語・中国語（簡体字・繁体字）。英語と日本語のほかは機械の訳です。おかしな所は知らせてください。

### 導入

- mod.io: <https://mod.io/g/transportfever3/m/easy-zoning>。または、ゲームの MOD ハブで「Easy Zoning」を検索してください。
- 手で入れる場合: ゲームは、`<Steam>/userdata/<あなたの ID>/3493540/local/mods/` の中の、名前がちょうど `hummer_easy_zoning_1` のフォルダからだけ読み込みます。
  - release の zip から: そのフォルダを作り、zip をその**中に**展開します（zip には上のフォルダがありません）。
  - GitHub から: `local/mods/` の中で `git clone https://github.com/hummer98/tpf3-easy-zoning hummer_easy_zoning_1`（別のフォルダ名では読み込まれません）。
  - そのあと、ゲームで MOD を有効にします。

### 開発

ファイルの役割・ツールの使い方は、上の英語の「Development」を見てください。テストはゲームなしで回せます。

```sh
luajit tests/run.lua
luajit tests/run_game.lua
TMPDIR=<作業用のフォルダ> python3 -m unittest discover -s tests
```

### ライセンス

[MIT](LICENSE) © 2026 hummer
