# mod.io page text

The in-game uploader has no description field: this goes to the mod.io web page.

**Summary:** Click a place in a town to zone the area around it as residential, commercial and industrial, or draw zones yourself. / 町の中をクリックすると、周りを住宅・商業・工業に分けます。区域は自分でも描けます。

## English: Easy Zoning

### About this mod

Easy Zoning zones a town into residential (R), commercial (C), industrial (I) and no-build (N) areas, so each kind of building grows where you want it.

### Motivation

I owe a lot to [Town Zoning](https://mod.io/g/transportfever3/m/town-zoning) and [Smart Zoning](https://mod.io/g/transportfever3/m/smart-zoning-v10). Watching a town grow into neat, orderly districts is a real joy. But placing three zones by hand in every single town became a bit of a chore. I wanted the zones to set themselves up, so I made this mod.

### Quick start

1. Click the Easy Zoning button (a town building) at the top left of the screen, to the right of the Data Layers button.
2. Press "Auto zone" and click near the middle of a town.
3. Move the cursor until the square covers the town, then click again. The residential, commercial and industrial zones are ready.
4. Let time run. Buildings are only removed while the game is not paused.

### Details

**The window:** while it is open, the map switches to the Towns Layer and shows the zones' colours. Closing it brings back the view you had.

**Auto zone:**

- Press "Auto zone", then click to set the center. Within 35 m of a junction, the center snaps to the junction. A preview follows the cursor.
- Move the cursor to set the size of the square (100 to 2000 m from the center to an edge, in steps of 50 m; it starts at 300 m) and click to make the zones. Above 800 m the preview is updated when the cursor stops for a moment. Right-click or Esc cancels.
- At a junction, the square turns with the road leaving it whose first stretch is longest, and is split along the streets.
- Anywhere else, the place you click is the center. A straight cross splits the square, in line with the nearest road within 35 m. The borders can run through the middle of buildings and lots.
- The areas are set automatically from how the existing buildings are spread. Of the four quarters, one is commercial, one industrial and two residential (1:1:2).
- While you set the size, Ctrl rotates the four quarters by 90° and Shift swaps commercial and industrial.
- One auto zone per town. If the square has no commercial or no industrial building, no zone is made and the window says why.

**Draw zones yourself:** pick Residential, Commercial, Industrial or No building, and a way to draw: "Drag" (a rectangle; the initial setting) or "Click points" (a polygon: click the corners in order, then the first corner again or double-click to close; right-click undoes the last corner; up to 64 corners).

**Edit a zone:** click a zone to select it. Its window shows its type and a "Remove" button. For a residential, commercial or industrial zone, the type buttons change it between the three, and "Replace now" removes the buildings in the zone that do not fit its type, finished ones included. They cannot be brought back. Drag a point to move it, right-click a point to delete it. Near an edge, a mark shows where a double-click adds a point; the point goes on the edge. Snapping to junctions and roads (35 m), for a point you drag or a corner you click when drawing, can be turned on or off. Right-click, Esc or closing the window ends the selection. Zones smaller than 10 x 10 m and zones whose edges cross are refused.

**What the zones do:**

- In R, C and I zones, buildings of the wrong use built after the zone was made are removed, finished ones too.
- In an N zone, all buildings built after the zone was made are removed, finished ones too.
- This includes buildings under construction when you draw the zone. Finished buildings from before the zone was made, or last changed, stay until the town rebuilds them or you press "Replace now".
- "Replace now" leaves buildings that fit a zone overlapping it, finished buildings where an N zone overlaps it, and finished buildings under Historic Preservation when you press it. Up to 4 buildings a second go, only while time is running.
- Where R, C and I zones overlap, each of their uses may stay, whichever zone was drawn last. Draw R and C over each other for a mixed quarter. A zone drawn on top does not make that spot, say, industrial only: change the shape of the zone below instead. Overlaps in a game you already have work the same way.
- An N zone always wins over the zones it overlaps.
- When you draw an N zone you can also choose to remove the lots in it, finished buildings on them included (off by default): the streets along it are rebuilt without lots. Streets with vehicles on them wait their turn, and the window shows how many streets are waiting. Tram tracks are never removed.

### Coming from Town Zoning or Smart Zoning

The first time Easy Zoning runs in a game that has zones of those mods, it asks once whether to add them as Easy Zoning zones. Smart Zoning's strips (a line with a width) and Historic Preservation zones cannot be moved, because Easy Zoning has no such zones; the dialog shows how many. The other mod's zones are left as they are; after adding, remove that mod. Before you unsubscribe from it, take it off the mod list when you load the save, then save the game. The dialog does not come back once answered, and nothing can be moved after the other mod is gone. Added zones do not count as the town's auto zone.

### FAQ

**Nothing is removed. Is it broken?** Removal happens only while time is running, and can take about half a minute. While the game is paused, buildings in no-build zones and buildings of the wrong use are not removed; let time run and they are.

**Can I change a zone's type?** Yes, between residential, commercial and industrial: click the zone and pick the type in its window. Finished buildings stay; "Replace now" in the same window removes those that do not fit the new type. To change to or from a No building zone, delete the zone and draw a new one.

**Can I add it to a game I am already playing?** Yes.

**Languages:** English, Japanese, German, Dutch, Polish, Russian, French, Spanish, Italian, Brazilian Portuguese, Korean, Simplified Chinese and Traditional Chinese; all but English and Japanese are machine translations. Please tell me if something reads wrong.

License: MIT. Source code: https://github.com/hummer98/tpf3-easy-zoning

## 日本語: Easy Zoning

### この MOD について

町を住宅（R）・商業（C）・工業（I）・建設禁止（N）の区域に分け、建物を望む所に建たせます。

### 作った理由

[Town Zoning](https://mod.io/g/transportfever3/m/town-zoning) と [Smart Zoning](https://mod.io/g/transportfever3/m/smart-zoning-v10) には、大変お世話になりました。町が理路整然と並んでいく様子は、眺めているだけで楽しいものです。ただ、すべての町に毎回 3 つの区域を置いていくのは、少し大変でした。そこで、区域を自動で設定できるようにしたくて、この MOD を作りました。

### クイックスタート

1. 画面の左上、データレイヤーのボタンの右にある、町の建物の絵のボタン（Easy Zoning）を押します。
2. 「自動配置」を押し、町の中心の近くをクリックします。
3. 四角が町を覆う大きさになるまでカーソルを動かし、もう一度クリックします。これで住宅・商業・工業の区域ができます。
4. 時間を進めます。建物の撤去は、一時停止中は動きません。

### 詳しい使い方

**ウィンドウ：** 開いている間は、地図が町レイヤーに切り替わり、区域の色が出ます。閉じると、前に見ていた表示に戻ります。

**自動配置：**

- 「自動配置」を押し、クリックで中心を決めます。35 m 以内に交差点があれば、交差点が中心になります。カーソルにはプレビューがついてきます。
- カーソルを動かして四角の大きさ（中心から辺まで 100〜2000 m、50 m 刻み、初めは 300 m）を決め、クリックで区域ができます。800 m を超える大きさでは、カーソルを止めるとプレビューが更新されます。右クリックか Esc で取り消します。
- 交差点が中心のときは、四角の向きが、交差点から出る道路のうち最初の区間がいちばん長いものにそろい、道路に沿って 4 つに分けます。
- ほかの所では、クリックした場所を中心に、まっすぐな十字で 4 つに分けます。十字の向きは、35 m 以内のいちばん近い道路にそろいます。区域の境界が、建物や区画の途中を横切ることがあります。
- 今ある建物の分布から、エリアを自動的に設定します。4 つのうち、商業を 1 つ、工業を 1 つ、住宅を 2 つにします（1:1:2）。
- 大きさを決めている間は、Ctrl で区分けを 90 度回転し、Shift で商業と工業を入れ替えられます。
- 自動配置は町に 1 つです。四角の中に商業か工業の建物が無いときは作らず、理由をウィンドウに出します。

**自分で描く：** 住宅・商業・工業・建設禁止のどれかと、描き方を選びます。「ドラッグで指定」（矩形。初期設定）か「ポイントで指定」（多角形。角を順にクリックし、最初の角をもう一度クリックするかダブルクリックで閉じます。右クリックで 1 つ戻ります。角は 64 個まで）。

**区域の編集：** 区域をクリックすると選ばれ、区域のウィンドウに種類と「削除」のボタンが出ます。住宅・商業・工業の区域は、種類のボタンで、この 3 つの間で種類を変えられます。「いま置き換える」を押すと、区域の種類に合わない建物を、完成済みのものも含めて撤去します。元には戻せません。点のドラッグで移動、点の右クリックで削除ができます。辺の近くにマウスを置くと印が出て、ダブルクリックでその位置に点を追加できます（点は辺の上に付きます）。点を動かすときと、ポイントで描くときの、交差点・道路へのスナップ（35 m）は入・切できます。右クリック・Esc・ウィンドウを閉じると選択が外れます。10 m × 10 m より小さい区域と、辺が交差する区域は作れません。

**区域の働き：**

- 住宅・商業・工業の区域では、区域を作った後に建った、用途に合わない建物を撤去します。完成した建物も撤去します。
- 建設禁止の区域では、区域を作った後に建った建物をすべて撤去します。完成した建物も撤去します。
- 区域を描いたときに工事中だった建物も対象です。区域を作る前（形や種類を変えたときは、変える前）に完成していた建物は、町が建て替えるか、「いま置き換える」を押すまで残ります。
- 「いま置き換える」を押しても、重なっている区域の種類に合う建物、建設禁止の区域と重なる所の完成済みの建物、押した時に外観保存が付いている完成済みの建物は残ります。撤去は 1 秒に 4 棟までで、時間が進んでいる間だけ動きます。
- 住宅・商業・工業の区域が重なった所では、描いた順に関係なく、重なっている区域のどの用途の建物も残ります。住宅と商業を重ねると、両方が建つ街区になります。上に描いて「ここだけ工業」にはできないので、下の区域の形を直してください。今あるセーブで重ねている所も同じ動きになります。
- 建設禁止の区域は、ほかの区域と重なっていても必ず優先されます。
- 建設禁止の区域を描くときに、区域の中の区画を、建ち終わった建物ごと消すことも選べます（初期設定は切）。面する道路を区画なしで作り直します。車両が上にいる道路は順番を待ち、ウィンドウに作り直し待ちの本数が出ます。トラムの線路は消しません。

### Town Zoning・Smart Zoning からの移行

それらの MOD の区域があるゲームで Easy Zoning が初めて動いたときに、Easy Zoning の区域として追加するかを 1 回だけ聞きます。Smart Zoning の「帯」（線に幅を付けた区域）と「歴史保存」の区域は、Easy Zoning に同じ種類がないため移せません。移せない件数はダイアログに出ます。元の MOD の区域には触りません。追加のあとは、元の MOD を外してください。購読を解除する前に、セーブを読み込むときの MOD の一覧から外し、保存しておいてください。一度答えると二度と出ず、元の MOD を外したあとでは移せません。追加した区域は、町の自動配置に数えません。

### よくある質問

**撤去されません。壊れていますか？** 撤去は時間が進んでいる間だけ動き、30 秒ほどかかることがあります。一時停止中は、建設禁止の区域の建物も、用途に合わない建物も撤去されません。時間を進めると撤去されます。

**区域の種類を変えられますか？** 住宅・商業・工業の間は変えられます。区域をクリックして、区域のウィンドウで種類を選んでください。完成済みの建物は残ります。同じウィンドウの「いま置き換える」で、新しい種類に合わない建物を撤去できます。建設禁止に変えるとき・建設禁止から変えるときは、区域を削除して、描き直してください。

**遊んでいる途中のゲームに入れられますか？** 入れられます。

**対応する言語：** 英語・日本語・ドイツ語・オランダ語・ポーランド語・ロシア語・フランス語・スペイン語・イタリア語・ポルトガル語（ブラジル）・韓国語・中国語（簡体字・繁体字）。英語と日本語のほかは機械の訳です。おかしな所は知らせてください。

ライセンス：MIT。ソースコード：https://github.com/hummer98/tpf3-easy-zoning
