# Easy Zoning の e2e（自動ゲーム内テスト）と読める口

ここは、Easy Zoning の e2e を tf3ctl（remote_probe の命令の口）で回す段取り・読む値・合否の式と、MOD の状態を読む口をまとめる。G4・G5・G6 は開発の段（第 4・5・6 段）で加えた機能の e2e。計画と受入条件の元の記録は開発の側にあり、公開していない。

`T` は `python3 ~/.local/share/Steam/userdata/<SteamID>/3493540/local/mods/remote_probe_1/tools/tf3ctl.py --owner <名前>`。MOD の命令は、引数の JSON を命令の名前のあとに位置引数で渡す（例 `$T mod hummer_easy_zoning ui.click '{"p": [412, -31]}'`、読むだけなら `$T mod hummer_easy_zoning zone '{"id": 1}' --read-only`。content/remote_probe_ext.lua の頭の注記と同じ形）【推測: remote_probe の mod の引数の書き方は remote_probe の手引きで確認してから打つ】。

## 1. 読む口（content/remote_probe_ext.lua）

どれも GUI の Lua で、ゲームスクリプト `hummer_easy_zoning::/game_mechanics/easy_zoning/zoning.gs` の GAME_SCRIPT の state を読む。名前は【推測】（e2e 7a で確定する）。

### reads（ゲームを変えない。`--read-only` で、ユーザーのテストプレイ中も送れる）

| 命令 | 引数 | 答え |
|---|---|---|
| `state` | なし | `{revision, t, clock, zones, last, queue, nextId, saveN, diag, watch, build, waiting, wait, migrated, sent, sentOnce, watchLocal, pending}`。build は最後に自動配置の区域を作ろうとした 1 回にかかったもの: `{t, radius（R）, readR（読んだ円の半径 m、√2·R）, edges（円の中で読んだ道路の数）, buildings（円の中で読んだ建物の数）, ok, why, ms（読みと区分けと数えの合計）, netMs（道路の読み）, buildingsMs（建物の読み）, makeMs（split と数え。make.build）}`。時間は api.type.Clock で計り、時計が読めなければ時間の欄だけ無し。断ったとき（empty・no_commercial など）も入り、同じ表が last.build にも付く（町にもう区域があるとき・交差点が無いときは読む前に断るので、入らない）。ms が BUILD_SLOW_MS（200 ms）以上なら `[EasyZoning] build slow: …` を 1 行出す。dump にも同じものが `build` で入る。saveN は保存の回数（保存のたびに 1 増える）、diag は下の「state.diag」。watch は撤去する建物の見回り。町ごとの見回りの欄（mode・towns・sums ほか）は下の「state.watch」、`pending` は下の「state.pending」。それに加えて、円の見回り（区域ごとに円を読む前からの形。町ごとの見回りが使えない間と、`e2e.watch` で選んだときだけ動く。動いたことが無ければ次の欄は無し）の最後の 1 回（1 秒に 1 回。t で、いつのものか分かる）: `{t, ms, msMax, maxFrom, zones, of, buildings, sites, sent, left, loggedAt, listMs, readMs}`。区域は並びの番号を WATCH_CYCLE（3）で割った余りで組に分け、1 回に 1 組を見る（続けて作った区域は別の組に入る。1 つの交差点の 3 区域（group が同じ）も id が続くので別々の組に入り、それぞれ自分の円で読む。組の途中で作った区域は次の回に足す。1 組の大きさを超える数をまとめて作ったとき（移行など）は、組を作り直す）。zones はその回に見終えた区域の数、of は区域の数、buildings は円の中で列挙した数（SCAFFOLD がある本体では、円の中の SCAFFOLD を持つ entity の数。無い本体では円の中の町の建物の数）、sites はそのうち建設中だった数、sent は撤去を送った数、left はその回のあとに残っている組の数（区域が消えて空になった組も数える。0 なら次の回で組を作り直す。WATCH_MAX で止まった回は、見終えていない区域が次の回の組になる）、ms は 1 回にかかった時間（api.type.Clock、読めなければ無し）、msMax は WATCH_LOG_EVERY（60 ゲーム秒）の区切りの中での最大で、maxFrom はその区切りの始まりの t（区切りを過ぎると置き直す）、loggedAt は最後に `[EasyZoning] watch slow …` を出した t（20 ms 以上のときだけ、60 秒に 1 回まで。行の後ろに list・read の ms も出す）。listMs は円の中の列挙にかかった時間、readMs はそのあとの component の読みにかかった時間（その回の区域の合計。時計が読めなければ無し）。dump にも同じものが `watch` で入る。zones は 1 区域 1 行の要約（auto: `id, kind="auto", node, radius, center, town, uses[1..4]`、N: `id, kind="N", w, h, poly, clear`）。town は区域を作ったときに GUI（e2e.add では ext）が読んだ町の entity（読めなければ無し）、clear は N の「すぐに消す」（作ったあとは変わらない）。waiting は作り直し待ちの本数、wait は下の「state.wait」。last は最後のイベントの結果（下）。queue は見直し待ちの道路の数。`migrated` は移行ダイアログの答え（nil か `{answer（add・skip・none）, at, counts, ids, refused}`。ids は移した区域の id、refused は点検で捨てた数）。移した区域は zones の要約に `src`（`{mod="tz"|"sz", id}`）が付く。`sent` は撤去を送った建物の覚え（`{["<entity>@<timeBuilt>"] = 送ったときの s.t}`。timeBuilt が読めなければ `@-`。id は撤去のあと別の建物に使われるので、着工の時刻も鍵に入れる。鍵に `@` の無い前の版の覚えは、読み込んだときに捨てる、セーブとともに残る）。同じ建物に RESEND_AFTER（10 秒）のあいだ撤去を送り直さないためのもので、見張りのたびに RESEND_AFTER より古いものを外す。区域が 0 になると見張りが止まるので、その次の更新で空にする。watch.sent（その回に送った数）とは別。`sentOnce` は撤去を送った建物の、最後に送ったときの覚え（鍵は sent と同じ。`{t, x, y, built}`、セーブとともに残る。t は s.t、x・y は建物の中心、built は timeBuilt（読めなければ無し））。SENT_REMEMBER（60 秒）より古いものを見張りのたびに外し、区域が 0 になると sent といっしょに空にする。2 回目の送りを stats.sends.again に数えるためのもの。entity の id は撤去のあと別の建物に使い回されるので、中心が SAME_PLACE（1 m）以内で、built が両方にあるなら同じときだけ、同じ建物とみなす。`watchLocal` は Lua の状態ごとの送りの数え（`{[状態の印] = {sent, again, unlogged, t}}`。unlogged はログの行を出さなかった送りの数、下の sends の欄）。数えるのは game.lua のモジュールの表（game.mine）で、state の外にあるので、state が古い写しに戻っても戻らない。その状態が動き出してからの通しの数で、セーブの読み込みや新しいゲームでは 0 に戻らない（読むときは、前に読んだ値との差を見る）。送るたびに、その状態の分を watchLocal に写す（t は写したときの s.t。新しい WATCH_LOCAL_KEEP（32）状態まで）。again は、その状態が SENT_REMEMBER 以内に同じ建物へ 2 回送った数。印は状態ごとの表の番地で、ログの `removal sent` の行の `state …` と同じ。watchLocal 自体は state にあるので、state が戻ると写しも戻るが、次の送りで書き直される |
| `zone` | `{id}` | `{zone, points}`。zone は state の区域そのまま（auto: `center, node, radius, lines[{pts, why}], parcels[{poly, use, count{res,com,ind}, share, rule}], edited`、N: `poly`）。points は掴める点の番号表 `[{x, y, refs[{k, j}]}]`（k = 区画、j = 頂点。auto で区画をまたぐ点は refs が 2 つ以上）。**e2e.move・addPoint・delPoint の i はこの番号** |
| `trace` | `{id}` | その区域を作ったときのたどりの記録（node ごとの枝・角度・途切れた理由、fallback_rays、点を省いた記録 = why "thin"）。thin の `tol` は通った許すずれ（6・3・1.5 m。0 = 省かず元の点のまま）、`lines[k]` は区画の線 k の `before`・`after`（省く前後の点の数。中心と端を含む）と `tol`（道路の曲がりの分を引いた、その線で一番小さい許すずれ）。直近 20 組まで（auto の 1 組 3 区域は 1 つの記録を共有し、組のどの id でも読める） |
| `stats` | なし | `{stats, queue, waiting, edges, skip, t, clock}`。waiting は作り直し待ちの本数（wait の項目の数。ウィンドウの「作り直し待ち N 本」と同じ値）。stats は下の表。edges は飾りを付けた道路（`"n0-n1"`（小さい node が先）→ `{n0, n1, e, left, right, t}`。作り直しを送った直後は `e` が無く `pending=true`・`was`（古い id）・`misses`（読めなかった見直しの回数）・`area`（見直す円）で、次の見直し（SWEEP_INTERVAL 5 秒）で新しい id が `e` に入る。3 回の見直しで読めなければ行が外れ、skipped.pending_lost に数える。pending の行には、飾りを外す作り直しの行（left・right が false で、飾りの無い道路になる）も入るので、edges の行があっても飾りがあるとは限らない）。skip は以後触らない道路（`"n0-n1"` → why） |
| `dump` | なし | state の見やすい形を返し、同じものを stdout.txt に `[EasyZoning] dump …` の 1 行で書く（単体テストの fixtures に写す用）。sent・sentOnce は覚えている建物の数だけ（表でなければ 0）、watchLocal は state と同じ |
| `ui` | なし | `{written, wall, ui}`。区域のウィンドウが最後に書いた画面の状態: `mode`（idle・pick・size・draw・edit。第 6 段で n1・n2 を外し draw を追加）、`use`（draw の用途 R・C・I・N か無し）、`shape`（rect・poly）、`draft`（`{kind, n（点の数）, held（rect を押している間）, closable（閉じられるか）, pts（rect は p1・p2、poly は点の列）}` か無し）、`buttons`（`{auto, autoText（EZ_ADD_AUTO か EZ_AUTO_CANCEL）, uses（R・C・I・N の順に出ている鍵）, shapes, shapeSel, clearTip（「すぐに消す」に付けたツールチップの鍵: EZ_CLEAR か、押せない間の EZ_CLEAR_ONLY_N）, snapTip（スナップに付けたツールチップの鍵: EZ_SNAP か、自動配置（pick・size）の間の EZ_SNAP_ONLY_POINTS）}`。パネルを最後に組んだときに部品へ渡した鍵をそのまま返す（組む前は `{auto=false}`）。モードを変えた直後で、まだ組み直していなければ前の値。合否は frame の絵で決め、buttons は照らし合わせの参考）、`draftMarks`（いま下書きとして setZone に送っている印の数 `{points, area, line}`。点 0〜2 個で area = 0。line は点 1 つからマウスまでの線の帯で 1、ほかは 0）、`draft.angle`（矩形を回す角度、ラジアン。押したときのカメラから決めた値。読めなければ 0）、`aim`（マウスを最後に点と比べたときの値。`{water（水面の高さ。読めなければ無し。そのときは stdout.txt に `could not read the water's height` が 1 回だけ出る）, hover（つかめる点の番号）, at（その点の画面の px）, mouse（マウスの px）, fallback（画面の位置が読めず m の判定に戻ったか）, edge（マウスの下の線 `{a, b（両端の点の番号）, p（追加される位置、m）, px（その画面の px）, d（マウスからの px）, by（"screen" か "metres"）, ok（点を追加できるか）}`。線の 24 px の外・角の上なら無し）, mark（線の上の印の位置 [x, y]、m。出ていなければ無し）, lost（1 回目のクリックで選択から外れ、ダブルクリックなら戻る区域の id。無ければ無し）}`。読むだけで、カメラは読み直さない）、`selectedDrawn`（選んでいる区域の key のうち、選択の見た目 = 用途の色・alpha 1.0 で描いているものの数。選んでいなければ 0）、`size`（四角の中心から辺まで R、m）、`preview`（下の「ui.preview」）、`rebuilt`（プレビューを作り直した回数）、`option`（size で回転・入れ替えをして選んだ向きの番号 1〜8。選んでいなければ無し）、`tip`（プレビューの上では案内を出してよいか。口が読めるかは見ない）、`keyTip`（下の「ui.keyTip」）、`hover`（`{kind=point|edge|zone, id, i}`）、`drawn`（地図に描いている key の数。ウィンドウが閉じていれば 0）、`dragging`（そのうち、いまドラッグの形（用途の色・alpha 1.0）で描いている区域の key の数。ドラッグが無ければ 0）、`layer`（下の「ui.layer」）、`snap`、`selected`、`drag{i, p}`、`why`、`zones`（ウィンドウが知る区域の数）、`sent`、`open`、`message`（出している断りの札 EZ_WHY_*。町に区域があるときは EZ_WHY_TOWN_HAS_ZONE、町の名前が読めなければ EZ_WHY_TOWN_HAS_ZONE_ANON）、`messageVals`（札の {名前} に入れた値。`town` = 町の名前）、`text`（画面に出した断りの文そのもの。訳を通して値を入れたもの）、`whyTown`（断られた町の entity）、`clear`（「すぐに消す」のトグル）、`waiting`（画面の「作り直し待ち N 本」の N。0 のときは画面に行が出ない。ウィンドウを開いている間だけ新しくなる）。状態が変わったときだけ書く。`dialog` は移行ダイアログ: `{offered, decision（wait・none・show・done）, open, closedBy（button・esc）, text, lines[{mod, n, k}], sent{answer, seq}, why}`。closedBy は onClose で "esc" が入り、続く onClick（ボタン）が "button" に書き換える。ダイアログはウィンドウと別に、レイヤーのボタンの見回り（0.5 秒ごと）が開く。`zoneWindow` は区域のウィンドウ（第 5 段）: `{open, id, zone, type, serial, cls, err}`。open は addWindow が通って、まだ閉じていないか、id はウィンドウの id `hummer_easy_zoning.zone.window`、zone は中身の区域の id（開いていなければ無し。`selected` と同じであること）、type は出している種類の key（EZ_USE_R・EZ_USE_C・EZ_USE_I・EZ_USE_N）、serial は開くたびに 1 増える数（今のウィンドウの番号）、cls は位置のクラス（`hummer-easy-zoning-zone-window` か `hummer-easy-zoning-zone-window-beside-layer`）、err は addWindow・removeWindow が失敗したときの文（無ければ無し。同じ文は stdout.txt に 1 回だけ出る）。ウィンドウが閉じていても読める |
| `preview` | `{x, y, r?}`（か `{p:[x,y], r?}`） | 第 4 段。その座標にカーソルがあるときのプレビューを、ウィンドウの状態と別の controller で作って返す（ウィンドウが閉じていても通る。区域は作らない）: `{op, preview}`。preview は下の「ui.preview」の欄（`center` は中心の座標。スナップした交差点か、交差点が無ければ x, y そのもの）に加えて `parts[{use, poly}]`（3 区域の用途と多角形）。r を省くと初期の大きさ。答えはウィンドウの郵便受け（GUI のデータ）を通るので、`ui.*` と同じくレイヤーのボタンが画面にあること。町に区域があるか・重なりの判定は、ウィンドウが最後に読んだ区域で見る（区域の一覧はウィンドウを開いている間だけ読み直す）ので、区域を足した・消したあとは一度 `ui.open` してから使う |

ui.preview: `{node（スナップした交差点。交差点でない中心では無し）, free（交差点でない所が中心のとき true）, center（中心の座標）, d（カーソルからの距離 m。free では 0）, radius（R）, angle（四角の向き、ラジアン。free では十字の向きで、区分けに失敗したときも出る）, read（free のときだけ。その回に建物を読み直したら true、前の読みを使い回したら false）, n（区画の数）, uses[1..4]（区画ごとの用途、無ければ "-"）, option（使っている向きの番号 1〜8。建物の数で選んだときも出る）, chosen（回転・入れ替えで選んだ向きなら true）, polys（3 区域の点の数）, ms（最後の作り直しにかかった時間。Clock のマイクロ秒 ÷ 1000）, rebuilt, readR（道路と建物を読んだ円の半径 m）, edges（その円で読んだ道路の数）, buildings（その円で読んだ建物の数）, why}`。ウィンドウは交差点を選んだときに √2·800 m（≈ 1131 m）の円で読み、R が 800 m を超えたときだけ √2·2000 m（≈ 2828 m）で 1 回読み直す（readR で見分ける）。35 m 以内に 3 本以上の道路が集まる交差点が無いときは、カーソルの場所が中心になる（free = true）。free の大きい読みは建物だけで、中心のずれ + √2·R が読んだ円の半径に収まる間は使い回す（円の半径は √2·R が 1131 m 以下なら 1131 m、超えたら 2828 m。pick に入り直すと捨てる）。`preview` は毎回新しい controller で読むので、使い回しは `ui.pick`・`ui.size` で見る。町にもう区域がある・商業か工業が無いとき・道路を読む口が無いか表を返さないときは why（town_has_zone・no_reader・no_node・no_commercial・no_industrial・empty ほか）。

ui.keyTip: `{shown（マウスのそばの案内を出しているか）, text（その文。2 行）, rotate・swap（表示しているキーの名前。size に入るたびに api.util.getKeyName で読み、読めなければ Ctrl・Shift）, readable（最後の step で 2 つのキーの口を真偽値で読めたか。size にまだ入っていなければ無し）, err（口がエラーを返したときの文。同じ文は stdout.txt に 1 回だけ出る）}`。

ui.layer: `{assist（レイヤーのボタンの列を EZ が ConstructionMenuAssist にしているか、bool）, assistKind（"ConstructionMenuAssist" か "StandaloneTool"）, before（EZ を開く前に開いていたレイヤーのタグ、または "none"・"unknown"）, opened（開いたボタンの id。町のレイヤー menu.layers.townsButton）, restored（閉じたときにしたこと: close・open:<ボタンの id>・keep（前が町のレイヤーか読めなかった。畳むと町のレイヤーも閉じるので開き直す）・reopen:<ボタンの id>（プレイヤーが開いている間に別のレイヤーに変えていた。畳むとそれも閉じるので、そのレイヤーを開き直す）・none（プレイヤーが開いている間にレイヤーを閉じていた、または layers.BUTTON に無いタグのレイヤーに変えていたので触らない。後者は、いまの読み方（layers.read が返すのは layers.TAGS のどれか・none・unknown）では起きない）・skip（建設メニューが見えていて町のレイヤーを開かなかった））, now（今開いているレイヤーのタグか "none"。ui を読むたびに読み直す）}`。G4-1 は「assist = true」、G4-9 は「ConstructionMenuAssist／StandaloneTool」と書くので、両方を出している。
| `migrate` | なし | 移行ダイアログの中身を、ダイアログを開かずに読む。GUI の Lua で Town Zoning（tz）・Smart Zoning（sz）の state を読み、`migrate.offer` を作る: `{offer, sources[{mod, found, moved, lost, why}], zones, pending, why}`。offer は移せる区域があるか、zones は移す区域の件数（中身は出さない）、pending は元の MOD の entity はあるが state がまだ読めない（nil・読めない）か、why は MOD ごとの読めなかった理由（`no_mod`・`no_state`・`read_error`）。ダイアログの判定は pending の間 wait |

state.stats の中身:

| 欄 | 意味 |
|---|---|
| `removed` | 撤去した建物の数（合計） |
| `removedByUse.{R,C,I}` | 撤去した建物の用途ごと |
| `removedByWhy.{N, wrong_use}` | N の区域で撤去／区画の用途に合わず撤去 |
| `removedByZone["<区域 id>"]["<区画の番号>" か "N"]` | 区域・区画ごと |
| `refused.<why>` | 区域の追加・編集を断った回数（理由ごと） |
| `rebuilt` | 飾りのために作り直した道路の数 |
| `sentByKey["n0-n1"]` | その道路に作り直しを送った回数（e2e 12 で同じ道路を二度送っていないかを見る） |
| `townless` | 町を読めずに（town 無しで）通した自動の区域の数 |
| `waitDropped` | 作り直し待ちから取り出したとき、道路の node が違った・消えていたので捨てた数 |
| `sends.{sent, held, again}` | 見回りが撤去を送った数／円の見回りが見た建設中の建物で（町ごとの見回りでは数えない）、sent に RESEND_AFTER（10 秒）以内の覚えがあって送り直さなかった回数（区域の判定の前に数え、円ごとに 1 回。円が重なると 1 回の見張りで 2 回数えることがあり、撤去の対象から外れた建物も入る）／撤去を送ったとき、その建物に SENT_REMEMBER（60 秒）以内に送った覚え（sentOnce）があった回数。again が増えるのは、送った撤去が効かず RESEND_AFTER のあとに送り直したとき。sent・sentOnce・stats は同じ保存される state にあるので、state が古い写しに戻ると 3 つとも戻り、again は増えない（0 でも、送り直しが無かった証にならない）。その場合の手がかりは state の外にある 2 つ: watchLocal（同じ Lua の状態が送り直したら、その状態の again が増える）と、送るたびに stdout.txt に出る `[EasyZoning] removal sent: entity <id> at (<x>, <y>), t <s.t>, game <ms> ms, state <印>` の行（同じ状態の 2 回目は後ろに `, again in this state (<数>)`）。行は 1 つの Lua の状態で WATCH_LOG_EVERY（60 ゲーム秒）に SEND_LOG_MAX（20）行まで。超えた送りは数えるだけで、次に出す行の後ろに `, <数> sends before not logged` が付く。別の Lua の状態が古い写しから同じ建物に送ったときは、どちらの again にも出ず、ログに同じ entity の行が 2 つ（印が別）出る。sent は送ったもの（エンジンが受けたかは見ていない） |
| `tramSkipped` | トラムの車線を写せず、作り直さなかった道路の数 |
| `skipped.<why>` | 触らなかった道路（not_street・decorated・objects・busy・unreadable（使用中かを読めず、今回だけ見送り）・tram_lost・split ほか。道路と理由の組で 1 回。busy・tram_lost・split は N の区域を消すと、道路のどこかがその円に入る分を忘れて見直す。pending_lost は作り直したあと新しい id を MAX_TRIES（3）回の見直しで読めず、edges の行を外した。unreadable には node が数値でない道路も入る） |

state.watch（撤去する建物の見回り。町の建物は町ごとに 24 秒の同じ番で着工するので、町ごとに 24 秒に 1 回、着工の時刻だけを読み、前回より後に着工したものを調べる。区域の時刻（`zone` の答えの zone.since、gameTime の ms。作った・形を変えた・重なる区域が変わった時）以後の着工なら、完成していても撤去する）:

| 欄 | 意味 |
|---|---|
| `mode` | いまのやり方。"town"（町ごと）か "circle"（円）。dt > 0 の update が 1 回も無ければ無し |
| `why` | 円を使っている（`e2e.watch` で town を選んでいるときは、町を読めていない）理由: no_time（gameTime が読めない）・no_map（町の建物の一覧が読めないか空）・no_built（建物があるのに timeBuilt が 1 つも読めない町がある）・no_town（区域のまわりの建物の町が 1 つも読めない）・chosen（`e2e.watch` で選んだ） |
| `retry` | 円から町ごとに戻るのを次に試す s.t（1 分ごと） |
| `chosen`・`shift` | `e2e.watch` で選んだやり方（ふつうは auto）と、番からのずらし（ms、ふつうは 0） |
| `waiting` | 撤去待ちの件数を区域ごとに `[{zone, n}]`（載せた区域の id。見回りが載せたものも入る）。空なら待ちは無い |
| `last` | 最後に町を見た 1 回: `{t, ms, towns（見た町の数）, buildings（timeBuilt を読んだ建物の数）, begun（前回の時刻より後の着工の数。区域の外も入る）}` |
| `towns[{town, phase, seen, next}]` | 見る町（区域の中か 200 m 以内に建物がある町）ごとの、番（timeBuilt ÷ 24,000 の余り、ms。分からなければ無し）・前回見た時刻・次に見る時刻（gameTime の ms） |
| `pending`・`slow` | 撤去を待つ建物の数と、そのうち 2 分おきにしか試さなくなったもの（5 回送っても残る、30 回読めない・送れない）の数。撤去を送ったあとも、消えたのを見るまで（約 10 秒）は残る |
| `fresh` | 作った・変えたあと、まだ全体を見ていない区域の数（数秒で 0 になる。円の間は減らない） |
| `sums` | 重さの合計。部分ごとに `{n（回数）, ms（合計）, max（1 回の最大）}`: watch（1 回の update の見回りの全体。下の save と late 以外の部分を含む）、map（町の建物の一覧を取る）、towns（町を見る）、collect（区域の町を 5 秒に 1 区域ずつ集め直す）、fresh（区域を作った・変えた直後の 1 回）、list（待ちの一覧の送り）、circles（円の見回り）、late（区域を変える・消す・重ねる前の読み。操作したときだけ）、save（毎 update の state:set。1 回遅れて足す）。時計が読めなければ ms は 0。`e2e.watch` を送ると全部 0 から |
| `seconds`・`perSecond` | sums を数え始めてからのゲームの秒と、見回りの 1 ゲーム秒あたりの ms（sums.watch.ms ÷ seconds） |

state.pending（撤去を待つ建物。1 秒に WATCH_MAX（4）件まで送る。送る前に毎回読み直し、区域が消えた・動いた・重なったで合法になったものは外す）: `"<entity>@<timeBuilt>"` → `{e, built, x, y, use, go, was, seen, sends, tries, next, since}`。x・y・use は最後に読めたときの中心と用途、go は「完成していても撤去してよい」と認めた区域の id（まだ読めず分からなければ無し。その区域が消えるか、建物から外れると無効で、区域を足す・動かす・消すたびに全件を判定し直す）、was・seen はまだ読めていない建物だけにあり、入れたときの区域の写し（WAS_MAX（20）件、区域の合計 WAS_ZONES（200）個まで）と、そのとき建設中だったか、sends は送った回数、tries は読めなかった・送れなかった回数、next は次に試す s.t、since は入れたときの s.t。

state.wait（作り直し待ち。2026-12-18。作り直しは全部ここから出る。見直しで見つけた道路と、車両が通っていて作り直せなかった道路が入り、WAIT_DELAY（10 秒）ごとに 1 本ずつ試す）: `"n0-n1"` → `{e, n0, n1, a, b, why, tries, fails, next, since}`。e は積んだときの辺の id、a・b は道路の両端の座標（区域を消した・動かしたとき、列から外すかの判定に使う）、why は積んだときの左右の望み（参考の値）、tries は試した回数、fails は作り直しを送ってエラーが返った回数（WAIT_MAX_FAILS = 3 で外す。使用中かを読めない unreadable は数えず、10 秒あとにまた試す）、next は次に試すゲームの秒（s.t）、since は積んだときの s.t。車両が通っている（busy）間は stats.skipped.busy に数えず、tries だけ増える。作り直しを送った道路は edges の行が `pending=true` になる。そのうち `left`・`right` が false なのは、飾りを外す向き（remove）の作り直しだけ（付ける向きの行は、付けたい側が true）。見直し（sweep）が 5 秒ごとに読むのは、すぐに消すが入の N の円だけ。切の N の円は、作った・消した・動かしたときの 1 回だけ読む。見直しで読んだ道路が unreadable で、飾りを外す向きのときは、wait に why=remove で入る（sweep がもう読まないため）。

state.diag（診断の数え。zoning.script.lua のモジュールの変数で、Lua の状態ごとに別に数え、ゲームの読み込みで 0 から数え直す。ゲームスクリプトは複数の Lua の状態で走りうる【計測】ので、s.diag は最後に保存した状態の写しで、どの状態かは `id` で分かる。続けて何回か読み、`id` が変わるかを見る。保存のたびに、その時点の写しが s.diag に入る。update のたびに保存する（下の「時計が進まない」の直し）ので、走っている間も入るが、読むのは一時停止のあと。読み込みの直後、最初の保存までは前のセーブの写しが見える。MOD の動きには使わない。`dump` にも出る）:

時計が進まない不具合（t・clock・nextWatch・nextSweep が一度も進まない）の原因と直し: ゲームでは state:get() が毎回同じ表を返すが、state:set しなかった書き換えは次の update までに保存の値に戻っていた【計測、2026-12-18 の診断の e2e: 同じ Lua の状態で dt 0.2 の tick 13 回、各 tick の直後の tickDtSum が毎回 0.2】。update が「時計のほかに変わったとき」と一時停止の間だけ保存していたため、tick で進めた時計は毎回捨てられ、一時停止の保存は戻った t 0 で書かれていた。直し: update のたびに保存する（dt > 0 の tick も。単体テスト「script: the state is saved on every update, and the clock goes on with it」）。

| 欄 | 意味 | 区別できること |
|---|---|---|
| `id` | その Lua の状態の札（diag の表の番地） | 読むたびに変わるなら、保存する状態が複数ある（ほかの欄はその状態の分だけ） |
| `updPos` | update が dt > 0 で呼ばれた回数 | 同じ `id` のまま 0 なら、その状態には走らせても dt > 0 の update が来ていない（別の状態に来ているかは、この欄では分からない） |
| `updZero` | dt == 0 の回数 | 一時停止の間の update の数 |
| `updNeg` | dt < 0 の回数 | 負の dt が来ているか |
| `updNaN` | dt が NaN の回数 | > 0・== 0・< 0 のどれにも当たらない数が来ているか |
| `updNonNum` | dt が数でない回数 | dt が数以外で来ているか |
| `nonNumType` | 最後に来た数でない dt の type | その型（string・userdata など） |
| `dtLastPos` | 最後の dt > 0 の値 | dt の大きさ（秒の刻みか、ms か） |
| `dtFirst`・`dtLast` | 最初と最後の dt（数でなければ `"type:<型>"`、NaN・inf は文字） | 読み込みの直後と今の dt |
| `curSame` | current() で state:get() が保存した表そのもの（raw == cur）を返した回数 | get が同じ表を返す作りか |
| `curHit` | 別の表だが saveN・revision の照合が当たった回数 | get が写しを返し、照合が効いているか |
| `curReread` | 照合が外れて zones.load で読み直した回数（最初の 1 回を含む） | 毎フレーム読み直しているか（curHit・curSame に比べて多いか） |
| `rereadRun`・`rereadRunMax` | 読み直しが今続いている回数・続いた最大 | 読み直しが続けて起きているか（1 ならその状態の最初の 1 回だけ） |
| `rereadRawType` | 最後に読み直したときの type(raw) | get が表でないもの（nil・userdata）を返したか |
| `rereadRawSaveN`・`rereadSavedN` | 最後に読み直したときの raw.saveN と、この Lua の状態が最後に保存した saveN | 照合が saveN で外れたか（get が古い保存を返す・数が変わって戻る） |
| `rereadRawRev`・`rereadSavedRev` | 同じく raw.revision と保存した revision | 照合が revision で外れたか |
| `rereadRawT` | 最後に読み直したときの raw.t | 読み直しで t がいくつに戻ったか |
| `rereadRawVersion` | 最後に読み直したときの raw.version | zones.VERSION と違えば、古い保存でなく新しい状態に置き換えられた |
| `events` | handleEvent の回数（名前を問わない。エンジンのイベントも入る） | その状態にイベントが届いているか |
| `eventsOwn` | そのうち名前が `hummer_easy_zoning.` で始まるもの | この MOD のイベント（窓・e2e.*）が届いているか |
| `errors`・`lastError` | guarded が捕まえたエラーの回数と最後の文（300 字まで） | ログに 1 回しか出ないエラーが続いているか |
| `ticks` | game.update が dt > 0 で呼ばれ、終わりまで戻った回数 | updPos と比べ、update の中で止まっていないか |
| `tickT`・`tickDtSum` | その直後の s.t と s.clock.dtSum | tick で t が進んでいるのに、保存された t が進まないか（読み直しで捨てられている） |
| `saves` | この Lua の状態での保存の回数 | saveN の増え方と比べる |

state.last（イベントごとに上書き。e2e の命令は自分の seq が last.seq に入るまで待つ）:
- 成功: `{ok=true, id, kind, seq, t}`、編集では加えて `op, i, p（寄せたあとの座標）, snap（snap_node・snap_edge・none）, snapId（寄せた先の node か辺）, changed（変わった区画の番号）`、削除では `removed=true`。
- 断り: `{ok=false, why, seq, t, …}`。why は not_junction・no_node・bad_radius・degenerate・bad_point・too_small・on_point・self_intersect・too_few・bad_edge・shared_center・overlap・stale・no_zone ほか。

### changes（ゲームを変える。占有の e2e で、自分が起動したゲームにだけ送る）

ゲームスクリプトのイベントを直接送る `e2e.*`（GUI を通さない）:

| 命令 | 引数 | 何をするか |
|---|---|---|
| `e2e.add` | `{node, radius, option?}` か `{p:[x,y], radius, option?}` か `{free:[x,y], angle, radius, option?}` | 交差点に自動の区域を作る（p なら近い node を探す）。option は向きの番号 1〜8（`ui.preview.option` と同じ番号）。省く・1〜8 の整数でないときは建物の数で選ぶ。free なら交差点を探さず、その場所を中心に、angle（ラジアン。無い・数でないときは 0）の向きの十字で分ける。free があれば node・p より優先し、座標でない free はそのまま送って `why="bad_point"` で断られる。ext が GUI の Lua で getClosestTown を読み、`town` を入れて送る。読む座標は、free があれば free だけ、無ければ p、それも無ければ node の座標。読めなければ town 無しで送り、ゲームは通して stats.townless に数える。同じ町にもう自動の区域があれば `why="town_has_zone"` で断り、last に `town`（町）と `id`（今の区域）が入る |
| `e2e.addN` | `{p1:[x,y], p2:[x,y], clear}` | 対角線の 2 点で N の矩形を作る。clear は true のときだけ「すぐに消す」（面した道路を作り直し待ちに入れる）。省く・true 以外は切（建設中の建物の取り消しだけ） |
| `e2e.addDrawn` | `{use, poly:[[x,y],...], clear?, shape?}` | 手で描いた区域を、GUI を通さずに送る（use は R・C・I・N、shape は rect・poly、clear は N だけ）。形の判定はゲームスクリプトの game.addDrawn。state の zones の要約に `hand`（rect・poly）、`last.n`（通ったときの点の数）。手描きの R・C・I は kind = auto で node・town・radius が無い |
| `e2e.remove` | `{id}` | 区域を消す |
| `e2e.setUse` | `{id, use}` | 区域の種類を変える（use は R・C・I）。画面の種類のボタンと同じイベント `hummer_easy_zoning.setUse`。通ると `last` は ok・id・use、同じ種類なら `same: true` も付いて何も変わらない。無い id は `why="no_zone"`、N の区域・N やほかの use は `why="bad_use"`。変えた区域は state の zones の要約に `useSet: true` |
| `e2e.replace` | `{id}` | 区域の種類に合わない建物を、完成済みも含めて撤去待ちに載せる。画面の「いま置き換える」と同じイベント `hummer_easy_zoning.replace`。通ると `last` = `{ok, op="replace", id, count（載せた棟数。すでに載っていたものを含む）, kept（外観保存で残した棟数）, unread（用途の読めない・読み取れない棟数）, t, seq}`。無い id は `why="no_zone"`、N の区域は `why="bad_use"`、円の一覧が読めないときは `why="unreadable"`。残りの件数は state の `watch.waiting` |
| `e2e.move` | `{id, i, p:[x,y], snap}` | 点 i を p へ（snap は true/false、初期 false） |
| `e2e.addPoint` | `{id, i, j?, p:[x,y], snap}` | 点 i と次の点（j を書けば点 j）の間の辺に点を追加 |
| `e2e.delPoint` | `{id, i}` | 点 i を削除 |
| `e2e.watch` | `{mode?: "auto"|"town"|"circle", shift?}` | 見回りのやり方を選ぶ試験用のイベント `hummer_easy_zoning.e2e.watch`（画面からは送らない）。auto = ふつう、town = 読めなくても円に戻らない、circle = 円だけ。shift は町を見る時刻を番からずらす ms（0 で戻す。例 12000）。省いたほうは前のまま。送るたびに watch.sums を 0 から数え直すので、何も渡さずに送れば数え直しだけ。答えは last = `{ok, op="watch", mode, shift}`、おかしな値は why = bad_param。選んだ値はセーブに残るので、終わったら `{"mode": "auto", "shift": 0}` を送る |
| `e2e.migrate` | `{answer: "add"|"skip"|"none", zones?}` | 移行の答えを、ダイアログを通さずにイベント `hummer_easy_zoning.migrate` で送る（M-4 の二度送り）。zones は add のときの区域（`{kind="auto"|"N", poly, use?, src?}`、無ければ空）。答え済みのゲームでは last.why = already_answered |

`e2e.*` の引数に rev は無く、区域の rev と照らさない（stale で断られない）。e2e は、直前に読んだ `zone` の番号で送る。ウィンドウ（`ui.*` とプレイヤーのクリック）の編集は、ウィンドウが知る区域の rev を付けて送り、その後に区域が変わっていれば `why == "stale"` で断られる。

答え: `{seq, ok, why, last, revision, zones}`。10 秒たってもゲームスクリプトの答え（last.seq）が来ないときは `{seq, queued=true}` を返す。そのときは `state` を読み、last.seq が同じ seq になったかで判定する（ゲームが止まっているとイベントが進まない。送る前に `run` などで動かしておく）。

区域のウィンドウを、プレイヤーのクリックと同じ道で動かす `ui.*`（e2e_bridge の形。レイヤーのボタンが画面にあること。ウィンドウが閉じている間は `ui.open`・`ui.close`・`ui.view` だけが通り、ほかは「the window is not open (send open first)」で断られる。先に `ui.open` を送る）:

| 命令 | 引数 |
|---|---|
| `ui.open`・`ui.close`・`ui.view` | なし。開いたままの `ui.open` は開き直さず（push しない）、答えに `already: true` を付ける（開いていなければ already は無い） |
| `ui.mode` | `{mode: "pick"|"R"|"C"|"I"|"N"|"idle", shape?: "rect"|"poly"}`（第 6 段。pick は主ボタン、R・C・I・N は手で描く用途。ほかの値は `bad mode`。中心の位置は `ui.pick`、区域の編集は `ui.select`） |
| `ui.shape` | `{shape: "rect"|"poly"}`（描き方の切り替え。ほかの値は `bad shape`）。描くのは rect が `ui.drag {from, to}`、poly が `ui.click {p}`（点の追加。最初の点の近くで閉じる）・`ui.double {p}`（閉じる）・`ui.right {p}`（最後の点を外す） |
| `ui.pick` | `{p:[x,y]}` か `{x, y}`。「自動配置」を押し、カーソルを p に動かしたのと同じ（プレビューを作る。35 m 以内に交差点が無ければ p が中心） |
| `ui.size` | `{p:[x,y]}` か `{x, y}`。pick の場所でクリックして中心を決め、カーソルを p に動かしたのと同じ（中心から p までが R）。交差点でない所でも進む。町に区域があるとき・道路を読む口が無いか表を返さないときは、中心を決めずに「no centre picked (<why>)」で断る（mode は pick のまま） |
| `ui.rotate`・`ui.swap` | なし。size の間の Ctrl（90 度回転）・Shift（商業と工業の入れ替え）と同じ関数を、キーを送らずに呼ぶ。答えの `consumed` は、プレビューを作り直したら true（待っていた大きさを先に作っただけで、向きは変わらないこともある。向きは `option` で見る）。size でなければ「not sizing」で断る |
| `ui.confirm` | なし。size のクリックと同じ道で区域を送る（R は今のまま）。size でなければ「not sizing」で断る。商業か工業の無い R では送らず size のまま |
| `ui.cancel` | なし。右クリック・Esc と同じ取り消し（pick・size・edit から idle） |
| `ui.select`・`ui.deselect` | `{id}`・なし。区域をクリックで選んで編集に入る／選択を外す |
| `layer.open` | `{layer}`（ボタンの id、例 `menu.layers.noiseButton`）。GUI で `openLayerRidge {layer, stack=true}` を打つ（本物のレイヤーのボタンの代わり。ボタンの onValueChange の道は通らない）。答えの `fired` と `ui`（ui.layer を含む）。ウィンドウが閉じていても通る。ゲームを変える命令の扱い |
| `ui.snap` | `{on: true|false}`（書かなければ切り替え。自動配置（pick・size）の間は、ボタンと同じく変えずに断る） |
| `ui.clear` | `{on: true|false}`（「すぐに消す」のトグル。書かなければ切り替え。次に作る N にだけ効く。R・C・I を描いている間は、ボタンと同じく変えずに断る） |
| `ui.move`・`ui.release` | `{p:[x,y]}`（世界の座標、m） |
| `ui.click`・`ui.press`・`ui.double`・`ui.right` | `{p:[x,y], reach?}`（reach = 掴む半径 m。ズームが無いので初期は input.GRAB_FALLBACK_M。click はマウスと同じく press のあとに離すので、reach を使う）。`ui.click` だけ `edge?`（辺の届く半径 m）も取る: 付けると、マウスのクリックと同じく、選択中の区域の点（reach）・辺（edge）の届く範囲のクリックは選択を保つ。付けなければ前のまま（区域の外なら選択が外れる） |
| `ui.drag` | `{from:[x,y], to:[x,y], reach?, hold?, angle?}`（press → move → release を 1 回で。hold = true なら離さない。angle は rect の角度に使うカメラの角度（ラジアン、rectAngle に通す）。無ければその時のカメラを読む） |

編集（`ui.select` のあと）で点を動かすのは `ui.drag {from: 点の座標, to: 動かす先}`（または `ui.press`・`ui.move`・`ui.release` を順に）。`ui.click` は同じ所で掴んで離すので、点はその場に置き直され（Snap が入なら寄せられ）、動かしたことにはならない。
| `ui.remove` | `{id}` |
| `ui.zoneClose` | なし。区域のウィンドウの ✕（onClose）と同じ道。選択が外れる（第 5 段。区域のウィンドウ 4 つの命令は、区域のウィンドウが開いている間だけ通り、閉じていれば「no zone window」で断る） |
| `ui.zoneBack` | `{both: true|false}`（省けば false）。区域のウィンドウの中の Esc（IA_MENU_BACK）と同じ道（controller.back）。`both: true` は、同じ 1 回の Esc が EZ ウィンドウの back にも届いた場合で、続けて同じ S.step で EZ の back を通す（畳みで取られ、EZ は開いたまま） |
| `ui.zoneDelete` | なし。区域のウィンドウの「削除」の onClick と同じ道。答えに送ったイベント（`event`・`param`・`sent`）が付く |
| `ui.zoneUse` | `{use: "R"|"C"|"I"}`。区域のウィンドウの種類のボタンの onClick と同じ道。答えに送ったイベント（`event`・`param`・`sent`）が付く。建設禁止の区域では「this zone's type cannot be changed」、ウィンドウが閉じていれば「no zone window」で断る |
| `ui.zoneReplace` | なし。区域のウィンドウの「いま置き換える」の onClick と同じ道。答えに送ったイベント（`event`・`param`・`sent`）が付く。建設禁止の区域では「this zone has no Replace now」、ウィンドウが閉じていれば「no zone window」で断る。結果の行は `ui` の `zoneWindow.result`（出ている文の鍵。EZ_REPLACED など）、棟数は `replaced`（`{id, count, kept, unread}`）、ボタンの有無は `zoneWindow.canReplace` |
| `ui.zoneStaleClose` | `{serial}`。前に開いていたウィンドウ（その serial）の onClose を、遅れて呼んだのと同じ道。serial が今のウィンドウと違えば何もしない。同じなら ✕ と同じ道（serial を見るのはこの入口だけ。✕ そのものは S.zw.open といま見えている区域で決める。ただし、閉じてすぐ開き直したときは、前の ✕ の遅れた知らせを 30 step の間だけ無視する） |
| `ui.mouse` | `{type: "Moved"|"Pressed"|"Released"|"Clicked"|"DoubleClicked", x, y, button?}`（x・y は画面の px で、`ui` の aim の mouse・at・edge.px と同じ座標。`frame` の絵の px と同じかは未確認。button は 0 = 左（初期）・1・2 = 右）。ゲームが呼ぶのと同じマウスの処理を通すので、角と線の当たりを画面の px で測る（`ui.click`・`ui.double` は世界の座標で、px の判定を通らない）。答えの `consumed` は、処理が返した値（true = ゲームに渡さない）。イベントは処理の中で送るので `event`・`sent` は付かない。ダブルクリックは Pressed・Released・Clicked・Pressed・DoubleClicked・Released・Clicked の順に 7 回。命令ごとに印を全部描き直すので、時間の計測には使わない |
| `ui.migrate` | `{answer: "add"|"skip"}`。移行ダイアログのボタンと同じ道（onClose → onClick）。ウィンドウが閉じていても通る。ダイアログが出ていなければ「no migrate dialog」で断られる |

答え: 成功は `{seq, op, result}`、断りは `nil, <why>`。probe は PICKUP（5 秒。ctx.timeout − 2 秒が短ければそちら）だけ待ち、ウィンドウが拾わないと依頼を取り下げて「no answer from the window in N s」で返る（レイヤーのボタンが出ていない）。STALE_WALL（30 秒、e2e_proto.lua）は、だれも拾わなかった依頼を捨てるまでの時間で、セーブに残った古い依頼が、あとで読み込んだときに動かないようにするためのもの。probe の待ちの長さではない。

## 2. 使うセーブと始める前

- セーブ probe-scene-a09-zoning-1（2005-05-24、公式 18 だけ、所持金 5,421 万）。町 Yarmouth（15938）。
  - 十字路 node 19205 (412,-31)。トラムの線路が辺 35169↔40814 を通る。
  - T 字路 node 19213 (406,57)。トラムは無い。
  - トラムの路線 Group 4 CW 39409。
- 起動: `$T launch --load probe-scene-a09-zoning-1 --add hummer_easy_zoning --purpose e2e`。セーブに入っていない MOD なので `--add` が要る。`--add` には modId を渡し、フォルダの名前は渡さない（フォルダの名前だと Start game で落ちる）。
- 始める前に読む（どれも読むだけ）:
  1. 町の developmentActive が true のままか。`$T town size --entity 15938 --factors 1,1,1 --dry-run` の答えで見る。false なら、場面の手順（試験用のセーブを作る側の az-dev-on.lua）で true に戻す。e2e 4・5 は町が育つことが前提なので、戻すまで進めない。
  2. 町の評判（urban_care）の今の値。towns.gs の state の `townStates[i].cachedRatings.urban_care.value` を eval で読む【ソース】。e2e 4 の撤去の前と後に読み、記録する（合否には入れない）。
  3. 路線 39409 の経路。`$T lines --problems` で 39409 の problems が 0 か（区域を作る前の時点で経路があること。e2e 6 の前提）。0 でなければ e2e 6 は「前提が崩れた」と記録し、場面を試験用のセーブを作る側に戻す。
- 2 つの区域は 1 つずつ作る。十字路（e2e 1）で作り、確かめたら `e2e.remove` で消してから、T 字路（e2e 2）を作る。T 字路は十字路から 88 m で、300 m の円がほとんど重なる。重なった所では両方の区域の用途が許されて（judge.locate の allowed）、撤去が減り、数えがずれる。

## 3. 段取りと合否

順番は 7a → 1 → 3 → 4 → (remove) → 2 → 6c → 5 → 5d → 12 → 13 → 6 → 6b → 9 → 11 → 14 → 7b → 10。

**第 4 段（2026-12-20）で変わった所**: 自動の区域は、1 回の add で独立した 3 区域（住宅・商業・工業、区画は 1 つずつ、`group` が同じ）になった。下の 1・2・3・6c・9・11 のうち、自動の区域を「4 区画の 1 区域」として読む式（`#parcels == 4`、refs が 2 つ以上の点、shared_center、`ui.mode {mode:"auto"}`・`ui.radius`）は古い。自動の区域は下の「G4」の G4-1〜G4-12 で見る。N の区域の段（5・5d・12・13・6・6b）、14・M・7b・10 はそのまま使う。

2026-12-18 から: N は「すぐに消す」（clear）を作るときに選び、初期設定は切。作り直しは全部 state.wait から出る（見直しで見つけた道路は、まず wait に入り、次の update 以後に作り直される）。自動の区域は町に 1 つ。

### 7a. probe の名前（最初の段）
- 読む: `$T eval` で `api.engine.system.gameScriptSystem.getEntityForGameScript("hummer_easy_zoning::/game_mechanics/easy_zoning/zoning.gs")`。
- 合格: -1 でない entity が返る。さらに `$T mod hummer_easy_zoning state --read-only` が `revision` を含む表を返す（エラーでない）。
- 不合格なら、名前の書き方（`.lua` の有無、`::/` の後ろ）を変えて引き直し、当たった形を game.lua の GAME_SCRIPT に直す。1〜6 には進まない。
- 確定した書き方を記録に残す。
- 時間の単位（続けて、同じ段で）: MOD の時間 s.t は GAME_TIME の gameTime / 1000（ms → s）で、dt は一時停止の判定と、gameTime が読めないときの代わりにだけ使う（game.tick。バニラの towns.script.tl 134〜149 と同じ形）。gameTime が ms で dt が s なのは【ソース、40464 の industries.script.tl 241〜243】だけで、ゲームでは測っていない。ここで確定する。
  1. `$T pause` のあと `$T mod hummer_easy_zoning state --read-only` の `clock` を読む（`src`・`gameTime`・`gameTime0`・`updateCount`・`dtSum`）。state は update のたびに保存されるが、値をそろえて読むため、読むのは必ず一時停止のあと。
  2. `$T run --days 5 --speed 4` で進める（終わると一時停止に戻る）。もう一度 `clock` を読む。Δ gameTime が 20000 未満なら、日数を増やして進め直す（数十秒の差で比べる）。
  3. 合格: `src` が 2 回とも `"gameTime"`、Δ updateCount > 0、かつ |Δ gameTime / 1000 − Δ dtSum| ≤ 0.05 × Δ dtSum。あわせて `t` が `gameTime / 1000` と同じ（±0.001）こと。
  4. 不合格のとき: `src` が `"dt"` なら gameTime が読めていない（world.clock の読み方を直す）。比 Δ gameTime / Δ dtSum を記録し、1000 から外れていれば game.tick の `/ 1000` と world.NEW_BUILDING_AGE（ms とみている）を、その比に合わせて直す。1〜6 には進まない。
  5. 確定した単位（gameTime は ms か、dt との比）を記録に残す。

### 1. 十字路
- 送る: `e2e.add {node: 19205, radius: 300}`。答えの ok が true で、id が返る。
- 読む: `zone {id}`、`trace {id}`。
- 合格の式:
  - `#zone.parcels == 4`。
  - 各区画の poly が単純で、面積の和が π·300² の ±1% に入る。
  - `zone.lines` の点のうち、why が follow のものは、`road --inspect-node` などで読んだ辺の上 ±5 m にある。
  - frame の絵で 4 色（住宅 緑・商業 青・工業 黄）の区域が見える。撮る前に区域のウィンドウを閉じる。

### 3. 割り当て
- 読む: 1 の区域の parcels[k].count と parcels[k].use。
- 合格の式:
  - 量 (a) で手計算する。商業 = count.com が最大の区画、工業 = count.ind が最大の区画。同じ区画が両方で最大なら、量の大きいほうがその区画を取り、もう一方は 2 番目の区画を取る。並んだら商業が取る。残りの区画が住宅。
  - その結果が state の use と一致し、use の並びが C 1・I 1・R 2 になる。
  - 商業か工業が全区画で 0 のときは、rule と notes の札（no_commercial・no_industrial・*_only_in_shared）が式どおりに立つ。

### 4. 撤去
- 前: stats を読み、評判を読む。around で区域の中の建物（id・用途）を記録する。
- 進める: `$T run --months 3 --speed 16`（--force は付けない）。
- 後: stats を読み、評判を読み、around を読み直す。
- 合格の式:
  - `stats.removedByWhy.wrong_use > 0`。
  - removedByZone[id] の区画が、建物の用途と区画の use の食い違いと合う。
  - 撤去に数えた entity が、around に残っていない。
  - 区画ごとに、新しく建った（前に無かった id の）建物のうち、用途が区画の use に合わないものが 0 個。または、まだ見つける前（町ごとに 24 秒に 1 回）か、撤去を待っている（`state.pending`）。
  - 用途に合う建物は消えていない。合わない建物も、区域を作る前（形を変えたときは、変える前）に建ち終わっていたものは消えていない。ただし、町が建て替えを始めて建設中に戻った建物は、消えてよい（judge.lua 1〜4 の「Smart Zoning の decide と同じ形」。前提が未確認なので、扱いは下の 5 の注と同じ）。
- 記録: 評判の前・後と、撤去の数。合否には入れない。
- 終わったら `e2e.remove {id}` で消し、state.zones に無いことを確かめる。

### 2. T 字路
- 送る: `e2e.add {node: 19213, radius: 300}`。
- 合格の式:
  - `#parcels == 4`。
  - lines の 1 本が `why == "extend_t"`。
  - その線の向きが、残りの 1 本の反対 ±1° に入る（trace の角度から読む）。

### 6c. 点を動かす（2 の区域で）
- 準備: `zone {id}` の points から、refs が 2 つ以上ある点（分割線の点）を 1 つ選び、番号を i とする。
- `e2e.move {id, i, p, snap: false}`（p は元から 10 m 動かした点）を送る。
  - 合格: refs に挙がった全区画の poly で、その頂点が p になる。`last.snap == "none"`。
- `snap: true` で、交差点から 20 m の点へ動かす。交差点は区域の中心（node 19213）以外を選ぶ。中心にはすでに中心の点があるので、そこへ寄せると `why == "on_point"` で断られる（ほかの点がある交差点も同じ）。
  - 合格: `last.snap == "snap_node"`、`last.p` がその node の座標 ±0.5 m、`last.snapId` がその node。
- `snap: true` で、交差点から 35 m より遠く、道路から 20 m の点へ動かす。
  - 合格: `last.snap == "snap_edge"`、last.p が道路の中心線の上 ±1 m。
- `snap: false` で、上と同じ点へ動かす。
  - 合格: last.p が送った p のまま。
- 自己交差する点へ動かす。
  - 合格: `ok == false`、`why == "self_intersect"`、zone の poly が変わらない。
- `e2e.addPoint {id, i, p}`（p は分割線の辺の中ほど）を送る。
  - 合格: 両側の区画に同じ点が入り、points の数が 1 つ増える。
- `e2e.delPoint` でその点を消す。
  - 合格: 両方の区画から消える。
- 中心の点（refs が 4 つ）を delPoint する。
  - 合格: `ok == false`、`why == "shared_center"`（3 つ以上の区画が共有する点は消さない。消すと真ん中に穴が開くため）、4 区画とも poly が変わらない、`stats.refused.shared_center` が 1 増える。
- 隣の区画に食い込む点へ動かす（外周の点を、隣の区画の中ほどへ。その区画の辺を越える位置）。
  - 合格: `ok == false`、why が `overlap`（辺が自分の区画の辺と交わるなら `self_intersect` が先に出る。その場合は別の点で引き直す）、zone の poly が変わらない。
- N の区域（e2e 5 で作るもの）でも、move・自己交差の断りを同じ式で確かめる。
- 終わったら 2 の区域を `e2e.remove` で消す。

### 5. N の区域（すぐに消すが切 = 初期設定）
- 送る: `e2e.addN {p1, p2}`（clear を省く）。トラムの無い道路（T 字路 19213 の近くの辺）に片側が面し、建物の建ち並ぶ所を含む矩形にする。
- 前に読む: N に面した辺の id と edgeDecorations、N の中の建ち終わった建物の entity。
- 進める: `$T run --months 12 --speed 16`。
- 合格の式（ユーザーの決定 A、2026-12-18）:
  - state.zones の N の `clear` が false。state.wait にも edges にも、その N に面した道路が入らない。辺の id と edgeDecorations が前と同じ。
  - 前に読んだ建ち終わった建物は、町が建て替えを始めない間は残っている。建て替えが始まって建設中に戻った建物は、消えてよい。これは開発の側の読み（ユーザーの原文「Town Zoning/Smart Zoningと同じ動作を期待します」から。決定の本文は「今ある建物は残す」）。Smart Zoning は N の中の建設中を、区域を描いた時刻と比べずに消す【ソース、smart_zoning.script.lua 237〜238】。Town Zoning の初期設定「Keep until rebuilt」は、区域を描いたあとの timeBuilt の建物を消す【ソース、stombor_zoning/zoning.script.lua 452〜453】。
    - 前提: build 40464 には SCAFFOLD がある（型の写しには載っていない）。町の建物の entity そのものに付き、始まりは timeBuilt と同じ【計測、2026-12-20】。MOD は SCAFFOLD がある本体ではそれで建設中とみて、無い本体では timeBuilt が 15 秒以内の建物を建設中とみる（world.lua の NEW_BUILDING_AGE と world.site）。建て替え（レベルの上げ下げ）でも同じ entity のまま timeBuilt が新しくなり、足場の start と同じ値になる【計測、2026-12-20、8 棟】。
    - そのため、建ち終わった建物が消えたときは、撤去の前にその建物の timeBuilt が新しくなった（または fileName が変わった）ことを読めたときだけ「建て替えなので合格」とする。読めないときは合格でなく「未確認」と書く。2026-12-18 の e2e（zoning-3） で 38717 が消えたのはこの形とみるが、timeBuilt を読めていないので未確認【推測】。
  - N の中で建ち始めた建物は、約 30 秒（ゲームの時間）のうちに、完成していても消え、stats.removedByWhy.N に数えられる（値を記録する）。
  - 1 年で removedByWhy.N が 0 で、N の中の建物も増えていなければ、もう 1 年進めて読み直す。それでも 0 なら「未確認（町が N の中に建てなかった）」と書き、N を建て込んでいる所に作り直して 1 回だけやり直す。

### 5d. N の区域（すぐに消すが入）
- 送る: `e2e.addN {p1, p2, clear:true}`。5 と別の、トラムの無い道路に片側が面する矩形にする。
- 読む: state.zones の N の `clear` が true。少し進め（`run --days 2`）、state.wait に面した道路が入り、wait から取り出されたあと stats.edges に入る。edges の各行の `e`（pending の行は、少し進めて `e` が入ってから）について、eval で BASE_EDGE の edgeDecorations を読む。
- 合格の式:
  - N に面した辺が edges に入り、left か right が N の側。
  - その辺の edgeDecorations に easy_zoning_blocker の飾りがある。
- 進める: `$T run --months 12 --speed 16`。
- 合格の式（進めたあと）:
  - N に面した側の PARCEL の数が、前より増えていない。
  - 対照として、N に面していない同じ程度の道路の PARCEL の数を同じ時に読み、そちらは増えている（町が育っている証）。

### 12. 車両の通過待ち（6 と同じトラムの道路で）
- 送る: 路線 39409 が通る道路（辺 35169 か 40814）に面して `e2e.addN {p1, p2, clear:true}`。
- 読む（少し進めて）: state.wait にその道路のキー `"n0-n1"` が入り、tries が増える。stats.skipped.busy が増えない。stats.waiting と ui の waiting（ウィンドウを開いていれば）が wait の本数と一致する。
- 13 と 14 をここで行う（wait の項目が残っている間）。
- 車両を道路から無くす: 試験用のセーブなので、その辺を通る路線の車両を止めるか売る。路線 39409 のトラムだけでなく、同じ辺を通るバスの路線 39408・44594 の車両も要る（2026-12-18 の e2e（zoning-3）【計測】。ほかのセーブでは、eval の `transportVehicleSystem.getVehicles({edge,n0,n1})` でその辺の車両を列べる）（手段はremote_probe の手引きの、試験用の地図の命令から。売るなら `--via gui`。`--via cmd` は使わない）。
- 合格の式（全部そろう）: (a) その道路が wait から消える、(b) 飾りが付く（edgeDecorations と state の edges）、(c) 辺の id が変わる、(d) stats.sentByKey のその道路のキーが 1。待ちの長さ（since から作り直しまでのゲームの秒）を記録する（10 秒の間を直すかを決める）。
- 続けて 6（トラム）の確認を、この作り直した辺で行う。車両を道路から無くせなかったときは、6 を車両の通らないトラムの線路のある道路で別に行う。

### 13. 列から外す（12 の車両を止める前）
- 送る: 12 の N を `e2e.remove {id}`（別の回で `e2e.move` で道路から離す）。
- 合格の式: 次の update で wait からその道路が消え、辺の id が同じ（作り直されない）。stats.waitDropped は数えの参考（形が違う理由で捨てた数）。終わったら 12 の N を作り直して続ける。

### 14. 保存と読み込み（12 の車両を止める前）
- 前: state に town のある auto の区域、clear が true の N、wait の項目がある。
- 手順: 一時停止のまま state を読む → 試験用の自分の名前のセーブに `save` → そのセーブを `load` → 時間を進める前に読む。
- 合格の式: zones の town・N の clear・wait の項目（e・n0・n1・a・b・why・tries・fails・next・since）と s.t が前後で一致する。進めたあと、ゲームの時間で 30 秒のうちに wait の項目の tries が増えるか作り直される。clock.src と clock.gameTime も記録する。

### 6. トラム（N はすぐに消すが入。12 のあとに、12 で作り直した辺で）
- 前（2 節の条件）: 2 節の 3 で読んだ路線 39409 の経路（problems 0）を確かめる。トラムの車線は路線の状態ではなく、辺の laneConfigs で判定する。
  - 十字路の辺 35169・40814 の laneConfigs を eval で読み、トラムの車線（transportModes のトラムの位置。fallback は {5,6,14,15}）があることを記録する。
- 送る: 辺 35169 か 40814 に面した N を `e2e.addN {p1, p2, clear:true}` で作る（12 で作ってあれば、それを使う）。トラム車庫の口（node 26908）とハブの口（node 44275）に、作り直しの範囲がかからない向きにする。
- 待つ: 少し進め（`run --days 2`）、stats.rebuilt・tramSkipped・edges を読む。
- 合格の式（どちらか）:
  - (a) 作り直された。edges のその辺の行（key は `"n0-n1"`）の `e` が、`was`（前の id）と違う新しい id で、pending が無い。その新しい id の laneConfigs にトラムの車線が前と同じ数だけある。
  - (b) 写せなかった。辺の id が同じで、`stats.tramSkipped` が 1 増え、skip のその辺が tram_lost。
  - どちらでも、路線 39409 の problems が 0 のまま（`lines --problems`）。0 でなくなったら、町の成長で切れた例（場面の記録）と分けるため、切れた点の座標と辺を記録する。

### 6b. 削除
- 送る: 6 の N を `e2e.remove {id}`。少し進める。
- 合格の式:
  - state.zones から消える。
  - edges からその辺の行が外れる。消す前に読んだ行の node の組（n0・n1）から今の辺の id を引き（`road --inspect-node` で 2 つの node をつなぐ辺。消すときにも作り直されて id が変わるため、前の `e` は使わない）、その edgeDecorations に飾りが無い。
  - その今の辺の laneConfigs にトラムの車線が残っている。
  - 39409 の problems が 0 のまま。
- 5 の N も同じように消し、飾りが外れることを読む。

### 9. GUI の経路
（第 4 段で `ui.mode {mode:"auto"}`・`ui.radius` は外した。自動の区域の GUI の経路は G4-3 で見る。下は町の断り・断りの道・作り直し待ちの表示・「すぐに消す」を見るときの元の段取りで、`ui.mode auto` → `ui.radius` → `ui.click` を `ui.pick` → `ui.size` → `ui.confirm` に読み替える）
- 送る（プレイヤーのクリックと同じ道）:
  - `ui.open`
  - `ui.mode {mode:"pick"}`
  - `ui.pick {p:[412,-31]}`
  - `ui.size {p:[712,-31]}`（R は p までの長さ、ここでは 300 m）
  - `ui.confirm`
- 合格の式:
  - 答えが成功。
  - state.last.ok が true で、`last.node == 19205`（`road --inspect-node 19205` で読んだ id と同じ）。
  - state.zones の新しい区域の `town` が、同じ座標で eval で読んだ `api.engine.util.town.getClosestTown` と同じ（町 Yarmouth）。
  - state.zones に区域が 1 つ増える。
  - `ui` の answer の message が無い。
- 町の断り: 区域を残したまま、`ui.mode {mode:"pick"}`（答えのあと idle に戻るため）→ T 字路 (406,57) を `ui.pick {p:[406,57]}` → `ui.confirm` で送る。
  - 合格: ui の message が EZ_WHY_TOWN_HAS_ZONE（町の名前が読めないときは EZ_WHY_TOWN_HAS_ZONE_ANON）、messageVals.town が町の名前、text が画面に出た文で、zones が増えない。frame の絵も撮る。
- 交差点でない所: 町の断りのあと、区域を消してから、`ui.mode {mode:"pick"}`（答えのあと idle に戻るため）→ `ui.pick {p:<道路の途中>}`（2026-12-18 の e2e（zoning-3） では (419,-150)）→ `ui.size {p:<そこから 300 m>}` → `ui.cancel`。区域が残っていると、町の断り town_has_zone が先に出る（2026-12-18 の e2e（zoning-3））。
  - 合格: ui.pick の preview で `free == true`、node が無い。ui.size のあと mode が size。配置までの確認は「F. 交差点でない所」。
- 断りの道: 続けて `e2e.add {node:<道路が 2 本以下の点>, radius:300}`。画面の操作では not_junction は出ない（その場所が中心になる）ので、試験用の口で見る。
  - 合格: `last.why` が not_junction で、zones が増えない。
- 作り直し待ちの表示: wait に項目があるとき、ウィンドウを開いて読むと、ui の waiting が state の wait の本数と同じ（0 のときは行が出ない）。ウィンドウを閉じている間、ui の zones と waiting は 0 を返す（2026-12-18 の e2e（zoning-3）【計測】）。
- 「すぐに消す」のトグル: `ui.clear {on:true}` → ui の clear が true。`ui.mode {mode:"N", shape:"rect"}` → `ui.drag {from:<角>, to:<対角>}` で作った N（第 6 段で N もドラッグで描く）の state.zones の clear が true。`ui.clear {on:false}` で戻す。
- frame でウィンドウが開いた絵を撮る。
- 終わったら区域を消す。

### 11. 町に 1 つ
- 送る: `e2e.add {node:19205, radius:300}`。
- 合格の式:
  - zones の town が町 Yarmouth の entity。stats.townless が 0。
  - T 字路で `e2e.add {node:19213}` → last.why が `town_has_zone`、last.town が同じ町、last.id が今の区域。zones が増えない。
  - 十字路から 30 m の点で `e2e.add {p}` も同じく断られる。
  - `e2e.move` で点を動かしても town が変わらない。
  - N はその町に何個でも作れる。
  - 区域を `e2e.remove` で消すと、T 字路で作れる。

### G4. 第 4 段（G4-1〜G4-13）

使うセーブ: probe-scene-a09-zoning-1 に hummer_easy_zoning を入れたもの（上の 2 節）。十字路 19205 (412,-31)、T 字路 19213 (406,57)、町 Yarmouth（15938）。保存は `probe-a09-g4-*` の新しい名前で。区域は `state` の zones で数える（auto の区域は 3 つで 1 組、`group` で見分ける）。順番は G4-1 → G4-2 → G4-4 → G4-3 → G4-11 → G4-5 → G4-6 → G4-7 → G4-8 → G4-9 → G4-12 → G4-13 → G4-10（G4-4 と G4-13 は町に区域が無いうちに。区域があると `ui.pick` が town_has_zone で止まり、size に入れない）。

- **G4-1 開いたときの町のレイヤー**: ウィンドウを開く前に `ui --read-only` で `layer` を読む（assist = false、assistKind = StandaloneTool）。`ui.open` → `$T run --days 1`（updateDataLayers は 5 歩ごと）→ `ui`・frame。
  - 合格: `layer.assist == true`、`layer.assistKind == "ConstructionMenuAssist"`、`layer.opened == "menu.layers.townsButton"`、`layer.now == "menu.layers.towns"`、`open == true`。絵: 町のレイヤーの色の地図と EZ ウィンドウ。
  - あわせて記録する: `layer.before` が none か読めたタグか（unknown なら collectSubjectStates でタグが読めていない）。`layer.now` は ui を読むたびに isVisibleRecursive("menu.layers.window") と collectSubjectStates で読み直すので、now が towns なら、その id とタグの読み方が効いている【推測: どちらも G4-1 で確定する】。
- **G4-2 プレビューの計算**: `preview {x: 432, y: -31}`（十字路から 20 m）と `preview {x: 452, y: -31}`（40 m）。
  - 合格: 20 m: `preview.node == 19205`、`#parts == 3`（用途 R・C・I が 1 つずつ）、`0 < ms ≤ 50`。40 m（35 m の外）: node が無く、`free == true`、`center` が (452,-31)。ms が 50 を超えたらプレビューの作り方を切り替える材料に、0 なら不合格として手動 1 に回す。
- **G4-3 置いて確定**: `ui.pick {x: 432, y: -31}` → `ui.size {x: 712, y: -31}`（中心から 300 m）→ `ui`・frame → `ui.confirm` → `$T run --days 1` → `state`・`zone {id}`（3 つとも）。
  - 合格: 確定の前に `ui.size == 300`、`mode == "size"`、絵に四角の 3 区域のプレビュー。確定のあと zones が 3 増え（用途 R・C・I が 1 つずつ、`group` が同じ、`angle` が同じ）、住宅の区域は parcels が 1 つ（2 象限が 1 つの多角形）で、絵に住宅の 2 象限の間の線が無い。`angle` が十字路から出る辺のうち最初の区間がいちばん長い辺の向き（`road --inspect-node 19205` で読んだ辺の長さから）。3 区域の多角形と用途が、同じ R の `preview {x: 432, y: -31, r: 300}` の parts と同じ（点ごとに ±0.01 m）。`mode == "idle"`。
- **G4-4 取り消し**: 町に区域が無いうちに `ui.pick {x: 406, y: 77}` → `ui.cancel`、`ui.pick {x: 406, y: 77}` → `ui.size {x: 406, y: 357}` → `ui` → `ui.cancel`。
  - 合格: `ui.size` のあとの `ui` で `mode == "size"`（size から取り消す道を通ったこと）。どちらの取り消しのあとも zones が増えず、`mode == "idle"`、`sent` が増えない。
- **G4-5 1 つずつ直す**: G4-3 の商業の区域を `ui.select {id}` → `zone {id}` の points から点 i を選び、`ui.drag {from: 点, to: 10 m 動かした所}` → `state.last`。続けて `ui.double {p: 辺の中ほど}`（点の追加）→ `$T run --days 1` → `ui`・`zone {id}` で points が 1 つ増えたのを見てから `ui.right {p: 追加した点}`（点の削除。区域が描き直される前に送ると、点がまだ無く、選択の解除になる）。
  - 合格: それぞれ `last.ok == true`、その区域の poly だけが変わる（住宅・工業の区域の poly は前と同じで、同じ位置にあった点も動かない）。終わりに `ui.deselect` で `mode == "idle"`。
- **G4-6 町に 1 つ**: G4-3 の区域があるまま `e2e.add {node: 19213, radius: 300}`。
  - 合格: `last.why == "town_has_zone"`。3 つのうち 2 つを `e2e.remove` で消しても、また断られる。3 つ目も消すと作れる（作れたら消して戻す）。
- **G4-7 T 字路**: `ui.pick {x: 406, y: 77}` → `ui.size {x: 406, y: 357}` → `ui.confirm` → `state`・`zone`・`trace`。
  - 合格: zones が 3 増える。住宅の区域は parcels が 1 つ（trace に extend_t の線があっても、住宅の多角形にその線の点が中ほどに残らない）。ゲームが落ちない。終わったら 3 つとも `e2e.remove`。
- **G4-8 前にレイヤーが無かったとき**: レイヤーを開いていない状態（`ui` の `layer.now == "none"`）で `ui.open` → `$T run --days 1` → `ui.close` → `ui`。
  - 合格: `layer.before == "none"`、`layer.restored == "close"`、`layer.now == "none"`。menu.layers.window の見え方も記録する。onUnmount の中で fireEvent を打っているので、stdout.txt にエラーが無いことも見る。
- **G4-9 前のレイヤーに戻す・開いたままレイヤーを変える**: `layer.open {layer: "menu.layers.noiseButton"}` → `ui.open` → `run --days 1` → `ui.close` → `ui`。続けて `ui.open` → `run --days 1` → `layer.open {layer: "menu.layers.trafficButton"}` → `ui` → `ui.close` → `ui`。
  - 合格: 1 回目: `before == "menu.layers.noise"`、閉じたあと `restored == "open:menu.layers.noiseButton"`、`now == "menu.layers.noise"`。2 回目: traffic にしても `open == true`、`layer.assistKind == "ConstructionMenuAssist"`。閉じたあと `restored == "reopen:menu.layers.trafficButton"`（プレイヤーが選んだレイヤーを、畳んだあとも開いたままにする。前の noise には戻さない）、`now == "menu.layers.traffic"`、`assistKind == "StandaloneTool"`。そのあと `layer.open {layer: "menu.layers.noiseButton"}` が今までどおり効く（`fired == true`、now が noise）。本物のボタンを押して EZ が消えないか（ユーザーの元の症状）は手動 5 だけで見る。
  - 直したこと（goal4-perf 23cfcc4）: ウィンドウを開く ts.push はスタックを空にしてから積むので、レイヤーのツールが外れ、ウィンドウがマウントする前に凡例が閉じていた（前は before が none になり、閉じると close で消えた【計測、第 4 段の e2e】）。いまは openWindow が push の直前に読んだレイヤー（pendingBefore）を before にする。開いたままの `ui.open` は push せず、答えに `already == true` を返す（開き直すと町のレイヤーが閉じるため。開いていないときは already が無い）。close と open は別の命令で送る。
  - 1 回目の `ui.open` の答えに already が無いこと、`ui` の before が noise であることを見る（before が none なら直す前の版が動いている）。
  - 3 回目（keep の道。開き直しは onUnmount の中から積むので、ツールの積み方を見る）: `layer.open {layer: "menu.layers.townsButton"}` → `ui.open` → `run --days 1` → `ui.close` → `ui` → `ui.open` → `run --days 1` → `ui` → `ui.close` → `ui`。合格: 1 回目の close で `restored == "keep"`、`now == "menu.layers.towns"`、続く `ui.open` で `open == true`・`assistKind == "ConstructionMenuAssist"`、2 回目の close のあとも `open == false`（EZ が開き直されない）、stdout.txt に ERROR が無い。
- **G4-11 表示は開いている間だけ**: G4-3 のあと `ui.close` → `ui` → frame → `ui.open` → `run --days 1` → `ui` → frame。
  - 合格: 閉じたとき `drawn == 0`、絵に区域の色が無い。開くと `drawn` が描いた key の数（3 区域なら 3）、絵に色がある。
- **G4-12 商業か工業の無い所**: 商業か工業の建物の無い交差点と R で `preview {x, y, r}` → `ui.pick` → `ui.size`（その R）→ `ui.confirm` → `e2e.add {node, radius}` → `state`。
  - 合格: preview の why が no_commercial（か no_industrial・empty）、confirm で送られず `mode == "size"`、ui の message が EZ_WHY_NO_COMMERCIAL など・text にその文が入っている、`open == true`。confirm の直後に frame を撮り、EZ ウィンドウの中（ボタンの行・大きさ・ヒントの下、区域の一覧の上）に理由の文が見える（ウィンドウの外・一覧の下に隠れていない）。`e2e.add` は `last.why` が同じ理由で断られ、zones が増えない（`e2e.add` はウィンドウを通らないので、その答えはウィンドウの文には出ない。プレイヤーの道ではない）。プレイヤーへの知らせは、ウィンドウの断りの文だけで、ゲームの通知は出さない（2026-12-20 の判断。理由: 確定はいつも EZ ウィンドウから押すので、理由はそこで見える。あとから通知を足すのも 1 段で済む）。場面の前提: 試験用のセーブにその条件の交差点があること（R を 100 m にして、商業か工業が入らない所を探す。無ければ試験用のセーブを作る側に頼む）。
  - 位置（goal4-perf 23cfcc4）: EZ は開くと町のレイヤーを開くので、凡例のウィンドウ（左 80・幅 420）がいつも出ている。confirm の直後の frame で、EZ ウィンドウが凡例の右（左 510）にあり、断りの文が凡例と重ならずに読めること。message・text は直す前と同じ。EZ ウィンドウのタイトルと ✕ が、左上のボタンの列（レイヤーのボタンと MOD のボタン）に隠れていないこと（上は 64。30 では MOD のボタンがタイトルに、左 510 では画面の上の中ほどのアイコンの列が ✕ に掛かった【計測、e2e】。64 で外れるかは【推測】で、この frame と、凡例を閉じた frame の両方で確認する。合格: ✕ とタイトルの両方が、画面の上の中ほどのアイコンの列（赤 2・黄 2）にも、左上のボタンの列にも掛からない。まだ掛かるなら、値を変える前に絵を付けて開発の側に 1 行で知らせる。区域の一覧が長いときにウィンドウの下端が画面の下のバーに掛からないかも、記録だけする）。開いた直後に位置が既定から右へ一度飛ぶか（ちらつき）も記録だけ。entity ウィンドウ（産業・町）と重なるかは frame で記録だけ（合否にしない）。直す前の位置（CSS なし）からのずれも 1 行記録する。
  - frame をもう 1 枚（traffic）: EZ を開いたまま `layer.open {layer: "menu.layers.trafficButton"}` → `run --days 1` → `ui`（`layer.now == "menu.layers.traffic"`）→ frame。合格: EZ ウィンドウが凡例の右のまま。
  - frame をもう 1 枚（凡例を閉じた。G4-12 の最後に置く）: EZ を開いたまま、試験用のセーブで `eval --write` で `pcall(api.gui.fireReactEvent, "constructionMenuActive", {active = false})` を送る（これでレイヤーが閉じる【計測、第 4 段の e2e】。新しい e2e の口は足していない）→ `run --days 1` → `ui`（`layer.now == "none"`）→ frame。合格: EZ ウィンドウが既定の位置（左上、上 64・左 80）に戻る。この frame で分かるのは「now が none になったら既定の位置に戻る」ことだけで、凡例の ✕ で閉じる道とは違う（✕ の道は手動で見る）。そのあとの段（G4-13）は町のレイヤーが閉じたまま始まるので、`ui.close` → `ui.open` で開き直してから続ける。
  - 注意: HUD フィルタ（id は同じ menu.layers.window）を開いたときに now が unknown になり、凡例と同じく右に寄るかは読んでいない【推測】。class が効くか（Window の meta の class に CSS の class が当たるか）も、この frame が初めての確認【推測】。
- **G4-13 ゲームスクリプトが断ったときの文**（条件 (1)。GUI の見積もりでは作れるのに、確定の側で断られる道を、町に 1 つで起こす）: 町 Yarmouth に区域が無いうちに、`ui` で `open` を読み、閉じていれば `ui.open`（G4-12 のあと開いたままなら送らない。開いたままの `ui.open` は push せず `already == true` を返すだけなので、送っても害は無い【ソース、layer.script.lua openWindow・e2e_bridge.lua】）→ `ui.cancel`（G4-12 は size のまま終わる。size から `ui.pick` を送ると、ボタンを押し直したのと同じに idle に戻り、pick に入らない【ソース、controller.setMode と e2e_bridge の pick】）→ `ui.pick {x: 432, y: -31}` → `ui.size {x: 712, y: -31}`（300 m）→ `ui` → `e2e.add {node: 19213, radius: 300}`（同じ町の T 字路。ウィンドウの pick の町の確認はもう済んでいる）→ `$T run --days 1` → `ui.confirm` → `$T run --days 1` → `ui`・`state`・frame。
  - 合格: `e2e.add` の前の `ui` で `mode == "size"`（GUI では断られていない）。confirm のあと `state.last.why == "town_has_zone"`、zones は `e2e.add` の 3 つだけ（confirm の分は +0）。`ui` で `open == true`、`mode == "idle"`、`message == "EZ_WHY_TOWN_HAS_ZONE"`（町の名前が読めないときは EZ_WHY_TOWN_HAS_ZONE_ANON）、`text` に文（町の名前 Yarmouth 入り）。frame で EZ ウィンドウの中（区域の一覧の上）に理由の文が見える。ゲームの通知は出ない。
  - スクロールの外に出る道は無い: EZ ウィンドウの中身はスクロールの無い BoxLayout で、断りの文はボタンの行・大きさ・ヒントのすぐ下、区域の一覧の上に出る【ソース、layer.script.lua の Window】。ウィンドウが画面より大きくなったときに下が切られるかは記録が無い【推測】が、切られるのは一覧の側。
  - 閉じた状態で答えが来る道（合否の項目）: 続けて `e2e.remove` で 3 つとも消し、`ui` で zones が 0 になったのを見てから（ウィンドウの区域の写しが古いと pick が town_has_zone で止まる）、もう 1 回（`e2e.add` は pick と size のあと。先に送ると pick が town_has_zone で止まる）`ui.pick {x: 432, y: -31}` → `ui.size {x: 712, y: -31}` → `e2e.add {node: 19213, radius: 300}` → `$T run --days 1` → `ui.confirm` → すぐ `ui.close` → `$T run --days 1`（閉じている間に答えを待つ） → `ui.open` → `ui`・frame。
    - 前提: ゲームの速度は 0 のまま（`run --days` の間だけ進む）。一時停止中にゲームスクリプトがイベントを処理するかは記録が無い【推測】ので、どちらの道を通ったかは `ui.close` の報告で決める: その報告の `ui.kept` が無ければ (a)（答えは閉じている間に来た）、`town_has_zone` がもう入っていれば (b) を通ったと記録する（合格の条件は同じ。(a) を通らなかったら、その旨と、一時停止中もイベントが処理される見込みを記録に残す）。`ui.close` から `ui.open` までの間は `ui` を読まない（`ui` の命令も `ui.open`・`ui.close` も、実行のあとに refresh を通すので、閉じたまま答えを受ける。読むと、どの時点で受けたかが分からなくなる【ソース、e2e_bridge.apply が u.refresh を呼ぶ】）。
    - 合格 (a 閉じている間に答え): 開き直したあとの `ui` で `open == true`、`message == "EZ_WHY_TOWN_HAS_ZONE"`（か _ANON）、`text` に文、`kept == "town_has_zone"`。frame で EZ ウィンドウの中（区域の一覧の上）に理由の文が見える。
    - 続けて (b 閉じる前に答え): `e2e.remove` で 3 つとも消し、zones が 0 を見てから、`ui.pick {x: 432, y: -31}` → `ui.size {x: 712, y: -31}` → `e2e.add {node: 19213, radius: 300}` → `$T run --days 1` → `ui.confirm` → `$T run --days 1` → `ui`（message が town_has_zone）→ `ui.close` → `ui`（`open == false`、message が無い） → `ui.open` → `ui`・frame。合格: 開き直したあとの message・text・frame が (a) と同じ。
    - 続けて (c 次の確定で捨てる): `e2e.remove` で (b) の 3 つを消し、`ui` で zones が 0 を見てから（残っていると pick が town_has_zone で止まる）、`ui.pick {x: 432, y: -31}` → `ui.size {x: 712, y: -31}` → `ui.confirm` → すぐ `ui`。合格: `kept` が無く、前の理由の message が無い（その確定の答えが来るまで）。プレイヤーに見える結果の確認で、覚えを捨てたのは最初の `ui.pick`（モードのボタン）か確定のどちらか、までは分けない（確定で捨てることはcontroller の単体テストが見る）。続けて `$T run --days 1` → `ui` で、この確定は通り（zones +3、message が無い）→ `ui.close` → `ui.open` → `ui` で message が無い（開き直しても文が出ない）。
    - 終わったら、(c) で作った 3 つを `e2e.remove`。
- **G4-10 保存と読み込み**: G4-3 の区域（作り直す）のあと N を 1 つ `e2e.addN` → `$T run --months 1 --speed 16` → `save probe-a09-g4-1` → `ui.open` のまま `load probe-a09-g4-1` → `ui`・`state`・frame。
  - 合格: stdout.txt に ERROR が無い、state.diag.errors が 0、auto の 3 区域がそのまま（group・poly・use）。N の中の建物の数が増えない、作り直し待ちの本数（state の waiting）が読めて増え続けない、M-9 が今までどおり。読み込みのあと前の絵が残らない（ウィンドウが閉じていれば `drawn == 0`、絵に色が無い）開いたまま load したあとの `ui` で message と `kept` が無い（前のゲームの断りが出ない。ボタンの onMount の forget とウィンドウの onMount の reopen の順は記録が無い【推測】ので、ここで見る）。

### L. 大きな区域（半径の上限 2000 m）

R の上限を 800 m から 2000 m にしたので、1 回の区域づくり（道路と建物の読み・split・数え）と、その区域の見張りが重くなりすぎないかを見る。2000 m の正方形の外接円は 2828 m で、800 m の 6.25 倍の面積を読む。使うセーブは上と同じ（十字路 19205 (412,-31)）。町に区域が無い状態から始め、終わったら `e2e.remove` で消す。

- **L1 プレビュー**: (a) probe の口: `preview {x: 432, y: -31, r: 2000}` → 続けて同じ所で `r: 300`（probe の preview は即時で、待たない）。(b) ウィンドウの道: `ui.open` → `ui.pick {x: 432, y: -31}` → `ui.size {x: 1212, y: -31}`（中心の十字路 412 から 800 m）→ `ui.size` を `x: 1412`・`1912`・`2412`（1000・1500・2000 m）と続けて送る → `ui` → 1 秒待つ → `ui` → `ui.cancel`。(c) 待たずに確定（(b) の後に続けて回すときは、先に `ui.cancel`。(b) の pick が残るため）: `ui.pick {x: 432, y: -31}` → `ui.size {x: 1412, y: -31}`（1000 m）→ すぐ `ui.size {x: 2412, y: -31}` → すぐ `ui.confirm` → `$T run --days 1` → `state`（区域ができたら `e2e.remove` で消す）。
  - 合格 (a): 2000 で `radius == 2000`、`readR` が 2828 ± 1、`#parts == 3`（か、why が no_commercial など、町の形による断り）。300 で `readR` が 1131 ± 1。`ms` は記録だけ（合否にしない）。
  - 合格 (b): 800 m の `ui.size` の答えの `ui.preview.radius == 800`（800 m までは即時）。1000〜2000 m の各 `ui.size` の答えで、`ui.size` はマウスに付いて変わり、`ui.preview.pending == true`、`ui.preview.radius` がその答えの `ui.size` より小さい（まだ作っていない）、`ui.rebuilt` は前の答えから 0 か 1 だけ増える（命令の間が 0.2 秒を超えると、その間に前の大きさで 1 回作り直すため【推測】。続けての 0 回を見るなら、1 回の eval で move を続けて呼ぶ）。1 秒待ったあとの `ui` で `ui.rebuilt` がちょうど 1 増え、`ui.preview.radius == 2000`、`pending` が無い、`readR` が 2828 ± 1。その `ui` の preview の `ms`・`edges`・`buildings` を記録する。frame を撮るなら、待つ前は 2000 m より小さい下絵、待ったあとは 2000 m の下絵が出ている。
  - 合格 (c): `ui.confirm` の答えで送られている（`event` が add、`param.radius == 2000`）か、2000 m の作り直しの結果の理由で断られている（`mode == "size"`、message が理由の鍵。前の 1000 m の結果では決めない）。state の `build.radius == 2000`（送られたとき）。
  - 前提: 待ちを見るのは GUI の onStep（ゲームの描画のステップ）なので、ゲームが止まっていても（速度 0）進むとみた【推測】。1 秒待っても `ui.rebuilt` が増えないなら、`run --days 1` を挟んでもう一度 `ui` を読み、どちらで増えたかを記録する。
- **L2 区域を作る**: `ui.pick {x: 432, y: -31}` → `ui.size {x: 2500, y: -31}`（R は 2000 に丸まる）→ `ui` で size と preview（ms・readR・edges・buildings）→ `ui.confirm` → `$T run --days 1` → `state`。
  - 合格: `ui.size == 2000`。state の `build.radius == 2000`、`build.readR` が 2828 ± 1、`build.ms` があり `≤ 500`、edges と buildings が 0 より大きい。zones が 3 増える（か、build.why が断りの理由で zones が増えない。どちらでも時間は読める）。
- **L3 見張り**: L2 の区域があるまま `$T run --days 10 --speed 4` → `state` の `watch`。
  - 合格: `watch.mode` が town で、`watch.sums.watch.max ≤ 20`。超えたら sums の部分ごとの max を記録する。円の見回りのとき（mode が circle）は `watch.msMax ≤ 20`（WATCH_SLOW_MS）で見て、超えたら `[EasyZoning] watch slow` の行の list・read の ms を記録する。
- **L4 ログ**: stdout.txt に ERROR と Lua のエラーが 0 行。`build slow` の行が出ていれば、その ms と数を記録する。
- 合格の目安の根拠: build は確定の 1 クリックで 1 回だけ走るので、0.5 秒までの止まりはプレイヤーが許せる範囲とみた【推測】。preview は、800 m までは R が 50 m 変わるたびに作り直す（50 ms を目安にしている）。800 m を超えると、ドラッグの手が 0.2 秒止まったときだけ 1 回作り直す（2026-12-22。2000 m で 1 回 178〜185 ms だった【計測】）ので、1 回の時間は合否にせず、作り直しの回数で見る。watch は 1 秒に 1 回、ずっと走るので、今の閾値 20 ms のまま。
- 結果で決めること: build.ms が 500 を超える・見回りの最大が 20 を超え続けるときは、上限を下げる（例 1500 m）か、読みと split を何回かに分ける。目安の中なら、上限 2000 m のまま出す。

### F. 交差点でない所（F-e1）

交差点でない所を中心にした自動配置。使うセーブは上と同じ。町に区域が無い状態から始め、1 か所ごとに `e2e.remove` で消す。場所は 3 つとも、35 m 以内に 3 本以上の道路が集まる点が無く、R 300 m の四角に商業と工業の建物が入る所を選ぶ: (a) 道路の途中（例 (419,-150)）、(b) 道路の曲がり角、(c) 35 m 以内に道路が無い所。(b)・(c) の座標は、始める前に `road` の読みで決めて記録する。

- **F-1 プレビューから配置まで**（(a)(b)(c) のそれぞれ）: `ui.open` → `ui.pick {p:<場所>}` → frame → `ui.size {p:<場所から x に 300 m>}` → frame → `ui.confirm` → `$T run --days 1` → `state`・`zone {id}`（3 つとも）→ frame。
  - 合格: ui.pick の preview で `free == true`、node が無く、`center` が送った座標と同じ（±0.01 m）、用途 R・C・I が 1 つずつ。確定のあと zones が 3 増え、node が無く、`angle` がプレビューと同じ。住宅は parcels が 1 つ。多角形と用途が、確定の前の `preview {x, y, r: 300}` の parts と同じ（点ごとに ±0.01 m）。
  - 向き: (a)(b) は `angle` が、場所からいちばん近い道路の線分の向き（90 度ごとに同じとみて ±1 度。道路の点の座標から計算）。(c) は 0。絵で、(a)(b) の十字が道路に沿っている。
- **F-2 交差点**: `ui.pick {x: 432, y: -31}`。
  - 合格: `node == 19205`、free が無く、`center` が十字路の座標。置いた結果は G4-3 で見る。
- **F-3 時間**: (a) の近くの同じ場所で、R 300・800・2000 m のそれぞれについて記録する。
  - 1 回目（建物の読みを含む）: `ui.cancel` → `ui.pick {p}`（R は初めの 300 m）の `ms`。800・2000 m は `preview {x, y, r}` の `ms`（毎回読む）。どれも `read == true`。
  - 2 回目以降（使い回し）: 300 m は、`ui.pick` を 20 m ずつずらして 5 回続ける。800・2000 m は、`ui.pick` のあと `ui.size` でその R にして 1 秒待ち（800 m を超えると、止まってから作り直すため）、R を 50 m 下げて戻す（下げた所と戻した所の `ms`）。`read == false` の値だけを使う。
  - 読み終わったら `ui.cancel`。合否に入れない。2 回目以降の目安は 50 ms で、超えたら値を見て、直すかを決める。`[EasyZoning] preview slow` の行の数も記録する。
- **F-4 保存と読み直し**: (a) の区域を残して新しい名前で保存し、読み直して `state`・`zone {id}`。
  - 合格: 3 つの区域が、保存の前と同じ多角形・用途・angle で残る。`ui.select` で選べ、`e2e.remove` で消せる。
- **F-5 断り**: 区域が無い状態で `e2e.add {free: [412], radius: 300}` と、`e2e.add {node: 19205, free: "x", radius: 300}`。
  - 合格: どちらも `last.why == "bad_point"` で、zones が増えない。
- **F-6 ヒント**: ゲームの言語を日本語と英語にして、それぞれ `ui.mode {mode: "pick"}` → frame。字の大きさは大と標準。終わったら言語と字の大きさを元に戻す。
  - 合格: EZ_HINT_PICK の文が枠からはみ出さず、単語の途中で折り返さない。
- **F-7 ログ**: stdout.txt に ERROR と Lua のエラーが 0 行、`Step() failed` が 0 行。

### R. 回転・入れ替えと種類の変更（G-e1・G-e2）

使うセーブは G4 と同じ（十字路 19205 (412,-31)）。町に区域が無い状態から始める。時間を進める前に、試験用の新しい名前で保存する。

- **R-1 キーの口**（最初に、これだけを短く）: `ui.open` → `ui.pick {x: 412, y: -31}` → `ui.size {p: [712,-31]}` → 1 秒待つ → `ui`。
  - 合格: `keyTip.readable == true`、err が無い、`keyTip.shown == true`。`keyTip.rotate`・`keyTip.swap` の文字をそのまま記録する（getKeyName の返りの形は記録が無い）。
  - readable が false・無しなら、react.onStep ではキーが読めていない。ここで止めて報告する。
- **R-2 回転と入れ替え**: R-1 の続き。`ui.rotate` を 4 回、`ui.swap` を 2 回、1 回ごとに `ui`。続けて `ui.rotate` → frame → `ui.size {p: [812,-31]}` → `ui` → frame。
  - 合格: 回すたびに `preview.uses` が 1 区画ずつ同じ向きへずれ、4 回で初めと同じ。入れ替えは R の区画が変わらず、2 回で戻る。`preview.chosen == true`、大きさを変えても `option` が同じ。`merge_failed` の向きは飛ばすので、その場合は 4 回より早く戻ってよい（絵と option を記録）。絵の色が uses と合う。
- **R-3 配置**: R-2 の続き。`ui.preview` を控えて `ui.confirm` → `state`・`zone {id}`（3 つとも）→ frame → `e2e.remove` で 3 つとも消す → `ui.open` → `ui.pick`・`ui.size`（R-1 と同じ）→ `ui` → `ui.cancel` → `ui`。交差点でない所（F の (a)）でも、回転 1 回・入れ替え 1 回で同じことをする。
  - 合格: 区域の用途と多角形が、確定の前の絵・`preview.uses` と一致する。確定のあと `keyTip.shown == false`。次の自動配置は `option` が無く `preview.chosen == false`。取り消しのあと `keyTip.shown == false`、絵にも案内が残らない。
- **R-4 案内の見た目**: 言語を日本語・英語・ドイツ語、字の大きさを SMALL と LARGE にした 6 通りで、size の frame と、住宅の区域を選んだ frame。案内はカーソルのそばに出るので、`pointer` で地図の上に動かしてから撮る。終わったら言語と字の大きさを元に戻して読み返す。
  - 合格: 案内の 2 行・EZ_HINT_SIZE・種類の 3 つのボタンが、切れず、はみ出さず、単語の途中で折り返さない（幅の見込みがいちばん厳しいのは英語の LARGE の種類のボタン）。案内がプレビューの色の見分けを隠さない。
- **R-5 案内とマウス**: size で `ui.mouse {type: "Moved", …}` を場所を変えて 5 回、間に `ui`。
  - 合格: 案内が出た前後で、size が続けて変わり、mode が size のまま。
  - `ui.mouse` は onMouse を直接呼ぶ。案内が出ると地図の action（Selector）が作り直されるので、そのあとに本物のマウスの知らせが届くかは、ここまででは分からない。続けて `pointer` で見る: カメラの中央を十字路に置き、`ui.cancel` で mode を idle に戻し、`ui.pick {x: 412, y: -31}` → `ui.size {p: [712,-31]}` → 1 秒 → `ui`（`keyTip.shown == true` を確認し、`size` と `preview.radius` を控える）→ `$T pointer 0.60,0.50`（窓に対する割合。EZ ウィンドウに重ならない地図の上で、窓の端から 0.02 以内には置かない）→ 1 秒 → `ui` → `$T pointer 0.65,0.50` → 1 秒 → `ui` → `ui.rotate` → `$T pointer 0.70,0.50` → 1 秒 → `ui`。`pointer` を始めたら `ui.size`・`ui.mouse` を送らない（送ると、どちらで変わったか分からない）。大きさが上限の 2000 m に張り付くと変わらないので、0.70 でも 800 m に届かない近さのカメラで行う。近すぎても変わらない（大きさは 50 m 刻み、下限 100 m）。目安は、画面の横幅が地図でおよそ 1300〜2700 m（真上に近い向きで中央が十字路のとき、0.60 で 130〜270 m、0.70 で 260〜540 m。概算【推測】）。直前の `ui.size` の 300 m と同じ値になると読み違えるので、`preview.d` も毎回控える。
  - 合格: `keyTip.shown == true` になったあとも、`pointer` で動かすたびに `ui` の `size` と `preview.radius` が変わり、mode が size のまま。変わらないときは、`ui.pick` だけを送った状態（案内はまだ無い）で `pointer` を動かし、`preview.center` が変わるかを見る。それは変わり、案内が出たあとだけ変わらなければ不具合。
- **R-6 種類の変更**: `ui.confirm` で区域を作り、住宅の区域を `ui.select` → frame → `ui.zoneUse {use: "C"}` → 1 秒 → `ui`・`zone {id}` → frame。続けて "I"、"R"。N の区域を選んで `ui.zoneUse {use: "R"}`。`e2e.setUse {id: 99999, use: "C"}`、`e2e.setUse {id, use: "N"}`。
  - 合格: 変えるたびに `zoneWindow.type`・区域の use・地図の色が新しい種類になり、`zoneWindow.open == true`、selected・多角形・rev は同じ、`useSet == true`。N と 2 つの断りでは何も変わらない（why は no_zone・bad_use）。
- **R-7 前からある建物**: 完成済みの住宅の建物が入る住宅の区域を "C" に変え、建物の id と数を控える → `$T run --days 60` → 同じ id を読む → 保存して読み直し、もう 1 回。
  - 合格: 変える前に完成していた建物は撤去されない（町の建て替えで消えたものは、撤去の記録に無いことで見分ける）。変えたあとに建ち始めた住宅だけが撤去の対象になる。
- **R-8 ログ**: stdout.txt に ERROR と Lua のエラーが 0 行、`Step() failed` が 0 行。
- **R-9 本物のキー**（夜間の e2e の OS の入力か、手動ゲーム内確認）: size で Ctrl を 1 回、Shift を 1 回、それぞれ押して離す。次に Ctrl を 3 秒押したままにする。pick で Ctrl を押したまま中心をクリックし、size に入ってから離して、もう一度押す。最後に、案内が出ている間に本物のマウスを動かし、地図の上を左クリックして確定する。
  - 合格: 1 回押すごとに 1 回だけ変わる。押したままでは 1 回。押したまま入ったぶんは数えない。カメラ・選択などバニラの操作が一緒に起きない（起きたら何が起きたかを記録）。案内が出たあとも、本物のマウスの動きで大きさが変わり、左クリック 1 回で区域ができる（R-5 の `ui.mouse` と `pointer` では、押したときの知らせが届くかは分からないため）。

### G5. 第 5 段（G5-1〜G5-9）

使うセーブ・場所は G4 と同じ: probe-scene-a09-zoning-1 に hummer_easy_zoning を入れたもの、十字路 19205 (412,-31)、T 字路 19213 (406,57)、町 Yarmouth（15938）。保存は `probe-a09-g5-*` の新しい名前で。区域のウィンドウは `ui` の `zoneWindow` で読み、絵は frame で見る。第 5 段で EZ ウィンドウから区域の一覧を外したので、G4-12・G4-13 の「区域の一覧の上」は「EZ ウィンドウの中」と読み替える。順番は G5-1 → G5-2 → G5-3 → G5-4 → G5-5 → G5-6 → G5-7 → G5-8 → G5-9。

- **G5-1 一覧が無い**: `ui.open` → G4-3 と同じ手順で区域を 3 つ作る（`ui.pick` → `ui.size` → `ui.confirm`）→ `ui` → frame。
  - 合格: EZ ウィンドウに区域の一覧が無い（ui の text に EZ_ZONES・行の文が無い。絵にも無い）。EZ_WAITING の行は答えを待つ間に出る。`zoneWindow.open == false`。
- **G5-2 選ぶと開く**: 住宅の区域を `ui.click {p: 区域の中}` → `ui` → frame。
  - 合格: `zoneWindow.open == true`、`zoneWindow.zone == selected ==` その id、`type == "EZ_USE_R"`。絵で区域のウィンドウに題「区域 <id>」と「住宅」と「削除」だけがある。地図をクリックしたときに区域のウィンドウが消える・隠れるなら記録する。
- **G5-3 編集しても開いたまま**: 同じ区域のまま、点を 1 つ `ui.drag {from: 点, to: 動かす先}`、辺を `ui.double {p: 辺の途中}`、点を `ui.right {p: 点}` → `ui`。
  - 合格: それぞれ last.ok（G4-5 と同じ）、`zoneWindow.open == true`、zone が同じ。
- **G5-4 切り替えと遅れた ✕**: G5-2 の `zoneWindow.serial` を控える → 商業の区域を `ui.click {p: 区域の中}` → `ui` → frame → `ui.zoneStaleClose {serial: 控えた serial}` → `ui`。
  - 合格: 切り替えのあと zone が商業の id、`type == "EZ_USE_C"`、serial が増え、開いているウィンドウは 1 つ（絵で区域のウィンドウが 1 枚）。古い serial の `ui.zoneStaleClose` のあとも `selected` が商業の id、`zoneWindow.open == true`（serial を見るのは probe のこの入口だけ）。stdout.txt に、切り替えのあいだの ERROR と `[HummerEasyZoning]` の失敗のログが無い（開いているウィンドウの中身を addWindow で置き換えるため）。絵で区域のウィンドウが 1 枚（removeWindow を打たないことは単体テストで見る。zoneWindow.err が無いことでは、前の removeWindow → addWindow の形と見分けられない）。
  - 注意: `ui.zoneDelete`・`ui.zoneClose` は bridge から開いている params を直接呼ぶので、ゲームが残した Button・Window の閉包は通らない。切り替えたあと実物の「削除」が、いま見えている区域を消すか、実物の ✕ が、いま見えているウィンドウを閉じて選択を外すかは、夜間の OS 入力の e2eで、G5-4 の切り替えのあとにクリックして見る。
- **G5-5 外す道**: (a) `ui.cancel` → `ui`。(b) `ui.select {id}` → `ui.zoneBack {both: false}` → `ui`。(c) `ui.select {id}` → `ui.zoneBack {both: true}` → `ui`。(d) `ui.select {id}` → `ui.zoneClose` → `ui`。(e) `ui.select {id}` → `ui.right {p: 点から離れた座標}` → `ui`。(f) 最後に `$T run --days 1` で間を置いて `ui.cancel` → `ui`。
  - 合格: (a)〜(e) どれも `zoneWindow.open == false`、`mode == "idle"`、selected が無い、EZ ウィンドウは開いたまま（`open == true`。(c) は 1 回の Esc が両方に届いた場合）。(f) の答えが `consumed == false`（idle の back は false を返す。本物の Esc では、ここで EZ ウィンドウの onClose が走って閉じる。今までどおり）。
  - 注意: `ui.cancel` は controller.back を時刻なしで呼ぶだけで、false のときも EZ ウィンドウを閉じない（閉じる道は通らない）。また時刻が無いので畳みも効かない【ソース、e2e_bridge.lua の cancel、controller.back】。そのため (f) で見られるのは「2 回目の Esc は取られない」ことまでで、EZ が実際に閉じるのは controller.back の単体テストと手動ゲーム内確認の 2 で見る。畳み（同じ S.step の 2 回目を取る）は同じ単体テストと (c) で見る。本物の Esc がどちらのウィンドウに届くかは手動ゲーム内確認の 2。
- **G5-6 削除**: 工業の区域を `ui.select {id}` → `ui.zoneDelete` → `$T run --days 1` → `state`・`ui` → frame。
  - 合格: `ui.zoneDelete` の答えの `event` が remove、`param.id` がその id、`sent == true`。state の zones からその id が消える（−1）、`zoneWindow.open == false`、`mode == "idle"`。絵に区域のウィンドウが無い。
- **G5-7 N の種類**: N の区域を 1 つ作る（`ui.mode {mode: "N", shape: "rect"}` → `ui.drag {from: 角, to: 対角}`）→ `$T run --days 1` → `ui.select {id}` → `ui` → frame。
  - 合格: `type == "EZ_USE_N"`。frame で「建設禁止」と「削除」だけ。
- **G5-8 位置**: 町のレイヤーを開いて（EZ を開くと開く）区域を選ぶ → `ui` → frame。`layer.open {layer: "menu.layers.trafficButton"}` → `$T run --days 1` → `ui` → frame。町のレイヤーを閉じた状態（G4-12 の最後と同じ `eval --write` で、`layer.now == "none"`）で `ui.select {id}` → `ui` → frame。
  - 合格: レイヤーのウィンドウがあるとき `zoneWindow.cls == "hummer-easy-zoning-zone-window-beside-layer"`、区域のウィンドウが EZ ウィンドウの右（左 940）にあり、レイヤーのウィンドウ・EZ ウィンドウ・画面の上の中ほどのアイコンの列のどれとも重ならない。レイヤーが無いとき `cls == "hummer-easy-zoning-zone-window"`、EZ の右（左 510）。EZ ウィンドウの上のボタンの列が 420 の幅に入っている（入らなければ、ボタンの列の幅を直す）。class が CSS に当たるかはこの frame が初めての確認【推測】。
- **G5-9 閉じる・保存と読み込み**: 区域を選んで区域のウィンドウを開いたまま `ui.close` → `ui` → `save probe-a09-g5-1` → `load probe-a09-g5-1` → `ui`。
  - 合格: 閉じたとき `zoneWindow.open == false`、load のあとも開いていない。stdout.txt に ERROR が無く、`could not open the zone window`・`could not close the zone window` の行も無い。

第 5 段の完了の条件は G5-1〜G5-8 で満たす。

### G6. 第 6 段（G6-1〜G6-18）

使うセーブは G4 と同じ。各段の合否は下の項目のとおり。読むのは `ui`（mode・use・shape・draft・buttons・draftMarks）・`state`（zones の hand、last.n）・`zone {id}`、送るのは `ui.mode`・`ui.shape`・`ui.drag`・`ui.click`・`ui.double`・`ui.right`・`e2e.addDrawn`。ui.drag・ui.click は controller を直に呼び、本物の押下・Released・CLICK_SLOP・PASS_PRESS の道は通らない（その道は夜間の G6-12 と手動ゲーム内確認）。

G6-13（灰の「すぐに消す」）。ui は class を返さないので、class は frame の絵で見る。ツールチップの鍵 `ui.buttons.clearTip` と class disabled は、同じ組み直しで同じ `controller.clearAllowed` から決まる（layer.script.lua）。先に `ui.open` でウィンドウを開く（G6-1 と同じ）。
- 灰に見えるか: `ui.mode {mode:"R"}` で R を描く状態にし、`ui` の use が R、buttons.clearTip が EZ_CLEAR_ONLY_N になったのを見てから frame。合格: 「すぐに消す」の地が NeutralMedium #808080（N で `ui.clear {on:true}` にしてから R にしたときは NeutralLight #b3b3b3）、絵が NeutralDark #4d4d4d で、隣の snap は灰でない。
- ツールチップが出るか: 同じ状態で、「すぐに消す」の上に `pointer` を置き（打ち方は remote_probe の手引きの `pointer` の節。座標は、先に撮った frame でボタンの中心の画素を測って `--px` で渡す。窓の端から 0.02 以内には置かない）、2〜3 秒待って frame。合格: EZ_CLEAR_ONLY_N の文が出る。N に戻して同じことをし、EZ_CLEAR の文が出る（enabled = false にすると出なかった前例があるため、両方を見る）。
- 組み直しで新しくなるか（前例: 作ったあとの部品に meta を後から付けると、ウィンドウが開かなかった）: `ui.mode` で idle → R → N と切り替え、毎回 `ui` の buttons.clearTip と frame を取る。合格: idle と N は EZ_CLEAR で灰でない、R は EZ_CLEAR_ONLY_N で灰。どの段でもウィンドウが開いたままで、stdout.txt に ERROR が無い。上の 2 項目の pointer を、R と N の後でもう一度当て、文が切り替わっている。
- 押した直後に checked の見た目が一瞬出ないか: 灰を押すのは本物の押下だけで（`ui.clear` は R・C・I の間は断る）、昼の e2e では送れない。夜間の e2e の OS の入力（打つ前の確認は G6-12 と同じ: カーソルの下と入力の焦点がゲームの窓、GetActive が false）で、R の灰（clear 切）を押したまま 4 秒ほど待って frame、離して 4 秒ほど待って frame を取る（frame の絵は数秒遅れるため）。合格は落ち着いた見た目で決める: 押している間の地が #808080 のまま（checked の #b3b3b3 にならない）、離したあとも切のまま、`ui` の clear が false。1 フレームだけのちらつきは frame では捉えられない（出ない根拠は、渡した value が部品の状態に勝つこと【ソース、builtin.lua 748〜767】）。入のまま R にした灰でも同じことをし、入のまま変わらない。夜間に回せないときは手動ゲーム内確認で見る。
- 押したときの音は e2e では判定できない（tf3ctl では音を聞けない）。手動ゲーム内確認で聴いて見る。

G6-14（矩形の角度）。カメラの向きを 2 通りにして、画面で同じ向きのドラッグをし、辺が画面の縁と平行かを frame で見る。先に `ui.open`、`ui.mode {mode:"R", shape:"rect"}`。
- (1) `$T camera --set 412,-31,400,0,<今の pitch>` → 4 秒待つ → `ui.drag {from:<十字路から 80 m 以上離れた点 A>, to:<A から画面の右下へ 60 m・40 m の点>, hold:true}`（angle は渡さない: カメラを読む道を通す）→ `ui` で draft.angle を読む → frame を 2 回（2 回目を使う）→ `ui.cancel`。
- (2) `camera --set 412,-31,400,0.6,<同じ pitch>` で同じことをする（to は、画面で同じ向きになる地図の点。frame から読む）。0.6 rad（約 34 度）は 90 度の倍数にしない（90 度の倍数では、符号の誤りが矩形の形に出ないため）。
- 合格: (1) と (2) の draft.angle が、それぞれの camera の angle を rectAngle に通した値（符号 +1 なら 0 と 0.6）。どちらの frame でも、下書きの矩形の 4 辺が画面の縁と平行（目で見て傾きが無い）。平行でなければ fail とし、どちら向きにずれたか（符号・ずれ）を書いて、rectAngle の向きを直す。stdout.txt に ERROR が無い。
- 送らずに `ui.drag` を hold なしで送り直すと、区域が +1、`zone {id}` の points が 4 つで、frame の区域も画面にまっすぐ。

G6-15（多角形の線）。`ui.mode {mode:"C", shape:"poly"}` → `ui.click {p}` を 1 回 → `ui.move {p から 50 m の地形の点}` → `ui` → frame。合格: draftMarks = {points 1, area 0, line 1}、frame で点からマウスの所まで C の色の細い帯が見える。`ui.move {p}`（同じ点）で line = 0。2 点目の `ui.click` のあとは line = 0（面と点だけ）。stdout.txt に ERROR が無い。

G6-16（選択の見た目とトグルの間）。区域を 2 つ以上描いた所で `ui.click` で 1 つ選ぶ → `ui` → frame。別の区域を選ぶ → `ui` → frame。何も無い所を `ui.right` → `ui` → frame。合格: selectedDrawn が、選んだ区域の区画の数・切り替えのあとも同じ数・外したあと 0。frame で、選んだ区域だけがドラッグ中と同じ濃さで、ほかは薄い。切り替えた前の区域は薄く戻る。同じ frame の EZ ウィンドウで、snap と clear のトグルの間に 4 px のすき間がある（くっついていない）。

G6-17（ダブルクリックで閉じたあと。夜間の OS の入力。打つ前の確認は G6-12 と同じ）。`ui.mode {mode:"C", shape:"poly"}` → 本物のクリックを 3 か所 → 4 か所目で、間隔 60 ms の本物のダブルクリック → `ui`・`state`。合格: 区域が +1、last.n = 4、ui に draft が無い。続けて次も見る。
- 2 回目を押したまま 1 秒待って離しても、draft が無い。
- 最初の角の上でダブルクリックして閉じても、draft が無い。
- 閉じてから 60〜200 ms の短い間隔で別の所を 1 回クリックすると、draft.n = 1（クリックが飲み込まれない）。
- 1 点目を打ち、右クリックで取り消した直後に同じ所をクリックすると、draft.n = 1。
- 2 回目を押したまま地図の上を動かして離すと、draft が無く、離したあとにマウスを動かしてもカメラが付いてこない（前と後の `camera` が同じ）。

G6-18（字の大きさ）。ゲームの字の大きさを Large にし、英語で起動 → `ui.open` → `ui.mode {mode:"N"}` → frame。Medium でも同じことをし、日本語の Large も 1 枚見る。終わったら字の大きさと言語を元に戻す。合格:
- 用途の 4 つのボタンの文が切れず、「No building」（建設禁止）の右に余白がある。4 つは等幅で、右端が主ボタン・ヒントの右端とそろう。
- ウィンドウの幅が Large で 552、Medium で 520（Small は 420 のまま）。ボタンの高さは 40 のまま。
- 区域を 1 つ選ぶと、区域のウィンドウが EZ ウィンドウの右に 10 あけて出て、重ならない（レイヤーのウィンドウが開いているときも）。
- レイヤーのウィンドウと区域のウィンドウを両方出したとき、区域のウィンドウの右端が画面の中にある（Large で左から 1492 UI px）。
- 赤い理由の文と作り直し待ちの行が、主ボタンの右端までで折り返し、切れない。

### M. 移行ダイアログ（M-1〜M-11）

使うセーブは Town Zoning か Smart Zoning の区域があるもの。読むのは `ui`（dialog）・`migrate`・`state`（migrated）・`last`、押すのは `ui.migrate`、二度送りは `e2e.migrate`。

### 7b. probe の値
- ゲームを変える命令を先に送らずに読めるかを見る。
  - ゲームをセーブから読み直した直後に、`--read-only` で state・zone・trace・stats・dump・ui を送る。
  - 合格: 6 つとも答えが返る。区域が無ければ zones が空、stats が 0 の表で、エラーではない。
- 1〜6 の間に読んだ値が、上の欄どおりに全部そろっていた（欠けた欄が無い）。

### 10. ログ
- 合格:
  - stdout.txt（終わったら keep-log）に ERROR と Lua のエラーが 0 行。
  - `[EasyZoning]` の行は、dump と、撤去を送った行（`removal sent`、送るたびに 1 行、Lua の状態ごとに 60 ゲーム秒に 20 行まで）と、閾値を超えたときの行だけ。
  - ゲームが落ちない。

## 4. 手動ゲーム内確認（ユーザー。e2e ではクリックとマウスの掴みを送れないため）

ゲームは `launch … --coop` で起動し、上のセーブ（1965 年以降・お金に困らない）で渡す。e2e で代えられないのは次の 2 つ。

- **5b. N の点を掴む**: N の「編集」で、角の点を掴んで動かせるか。木の多い所・建物の近くでも、点が掴めるか。掴み損ねが無いか、36 px の判定が狭すぎ・広すぎないか。自己交差する動かし方は断られるか。
  - (i) クリック: 自動・N の型で、動かさずにクリックして、区域ができるか・N の角が置けるか（押下を取らない今の作りで、離し（Released）が MOD に来るか）。そのクリックで、ゲームのウィンドウ（木・建物）が開かないか（MOD がクリックとして取ったときは、続く Clicked（左）も取る作り）。
  - (ii) ドラッグ: 自動・N の型で地図をドラッグしたとき、カメラが動き、区域が置かれないか。
  - (i) が効かないとき: content/gui/easy_zoning/controller.lua の `controller.PASS_PRESS` を false にして（押下を取る前の作り）、ゲームを再起動して (i) と (ii) をやり直す。false では (i) が効き、(ii) のカメラは動かないと見込む【推測】。結果（どちらの値で何が効いたか）を記録し、効いた値を既定にする。
  - e2e にできない理由: e2e は座標を直に渡すので、マウスが木や建物に取られるかは見えない。GUI のマウスが木より先に取れるかは【推測】。
  - (i)・(ii) を e2e にできない理由: tf3ctl は GUI のマウスの押下・離し・ドラッグを送れない。e2e の ui.click・ui.drag は bridge から controller を直に呼ぶので、レイヤーの Released・CLICK_SLOP（6 px）・PASS_PRESS・Clicked を取る道を通らない。押下を MOD が取らないときに離しが MOD に来るか、カメラが動くかは、どちらも【推測】（根拠にできるコードは見つかっていない）。
- **5c. 自動の区域の点**: 自動の区域の「編集」で、分割線の点を動かすと両側の区画が一緒に変わるか。線に乗せると印が出て、ダブルクリックで印の所に点が増えるか（線の上に付き、Snap が入でも寄らない）。少し外したダブルクリックで選択が残るか。点の右クリックで消えるか。点を動かすとき、Snap が入なら交差点・道路に寄り、切なら寄らないか。
  - e2e にできない理由: 形の変化は 6c で見ている。ここで見るのは、手で掴む・ダブルクリック・右クリックの使い心地。
