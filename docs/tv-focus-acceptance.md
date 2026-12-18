# TV 焦点换轨验收表（2.5.86+280，待 Jordan 审核后编译）

原则：抄糖葫芦 Haw 焦点机制（保证可见再落焦、先滚再落焦、边缘不吞键），不抄 UI、不搬代码（其仓库无 LICENSE）。显式段内方向键只走段表，几何最近邻回退已拆；弹层让位按「本页路由被盖住」判定，不限 PopupRoute（showGeneralDialog/底部弹层/自定义 Overlay 都让位）。板块落焦按 GlobalKey 锚点精确算 offset，TV/平板 cacheExtent 预构建全部板块；ensureFocus/板块重试带代际号，新按键作废旧链；落焦链按用途分 token（页面级/壳层侧栏/壳层顶栏互不作废）。显式段表命中的按键由页面 handler 返回 handled，未命中停住不回落几何；未接段表页面走几何最近邻但同步落焦（focusSync），不再延迟两帧、连续按键不互相作废。壳层进内容兜底只在焦点悬空或停在导航钮时回 tab，已进内容不抢回顶栏。

## 6 条真机路径

1. 侧栏 ↔ 顶栏：六钮上下循环、OK 进入；右键进顶栏站源，左边缘电视停住/平板回侧栏。
2. 顶栏 ↔ Hero ↔ 分类：顶栏右走站源→搜索→隐藏→刷一刷→排行榜→日历；下到 Hero 立即播放，再下到分类行；上键原路返回。
3. 分类 ↔ 第一板块：分类下键进继续观看/热门剧标题，再下进卡片行；卡片上键回标题，再上回分类。
4. 板块内左右到两端：行内逐张走，屏外卡先滚行再落焦不跳卡；行尾右键停住，行首左键电视停住/平板回侧栏。
5. 最后板块 ↔ 底栏/页尾：逐排下行继续观看→热门→漫剧→真人→AI→为你推荐→追剧速递，空板块落标题/重试不跳屏。
6. 详情返回原位：卡片 OK 进详情落立即播放，返回落原卡；分类 OK 落第一张图，返回先回分类列。

## 期望落点（debugLabel，TV_FOCUS_TRACE=true 时日志核对）

- 顶栏：home-source → home-search → home-hide → home-swipe → home-ranking
- Hero：home-hero-play ↔ home-hero-favorite
- 分类：home-category-<id> 逐个走，不跳搜索框
- 板块：home-rail-title-<标题> → home:<标题>:<剧id>
- 分类页：explore-selected-tab → explore-filter-<组=值> → explore-hero-play → explore-first-tile
- 网格：grid-tile-<剧id> 同列上下，首行上回 Hero/分类，末行下不吞键

## 未覆盖（审核时决定）

- 覆盖缺口：ExplicitFocusScope 只挂首页/分类页/TV 详情三处。设置/排行榜/搜索/日历/音乐/下载/历史/追剧/弹幕设置等页仍走几何最近邻，首页修好不等于全站修好；逐页接段表后挂标记，未接表前不要整页挂标记（方向键会停死）。
- 本表代码未编译（Jordan 指示先审核），编译后先跑 television_remote_test 与 focus_nearest_test 再装 TV 包真机验。

## 本轮 P0/P1 验收点

- 连续按 10 次下键，TV_FOCUS_TRACE 只出现一条连续链，无回跳、无 ensure-miss/rail-miss。
- 分类下键在空/加载/满数据都只滚到第一板块顶部，不跳过板块。
- 任意弹窗/底部弹层打开时方向键在弹层内走，不回页面。
- 网格同行右移不纵向滚屏，行尾续下一行才滚。
- 未接段表页面（如设置/排行榜）连续按方向键逐格走、不卡键迟滞；侧栏右键与顶栏下键进内容先后触发互不作废，内容页慢构建时焦点不被抢回顶栏。
