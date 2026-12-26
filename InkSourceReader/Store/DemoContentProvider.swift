import Foundation
import BookSourceEngine

/// Built-in offline demo book and template book source so the user can test
/// the full reading & source-editing experience immediately upon launch.
enum DemoContentProvider {
    static let demoSourceUrl = "https://demo.inksource.local"

    static func sampleSources() -> [BookSource] {
        [
            BookSource(
                bookSourceUrl: demoSourceUrl,
                bookSourceName: "砚书内置示例（Legado 模板）",
                bookSourceGroup: "示例模板",
                enabled: true,
                bookSourceComment: "标准 Legado 3.0 书源模板，可点击编辑查看规则写法，或通过右上角「导入书源」导入你的 Legado JSON / 香色闺阁 .xbs 书源。",
                searchUrl: "/search?keyword={{key}}&page={{page}}",
                ruleSearch: SearchRule(
                    bookList: "class.book-item",
                    name: "class.title@tag.a@text",
                    author: "class.author@text##作者：",
                    intro: "class.intro@text",
                    bookUrl: "class.title@tag.a@href",
                    coverUrl: "tag.img@data-src||tag.img@src"
                ),
                ruleBookInfo: BookInfoRule(
                    name: "id.info@tag.h1@text",
                    author: "id.info@tag.p.0@text##作者：",
                    intro: "id.intro@text",
                    coverUrl: "id.fmimg@tag.img@src",
                    tocUrl: "class.toc-link@href"
                ),
                ruleToc: TocRule(
                    chapterList: "id.list@tag.dd",
                    chapterName: "tag.a@text",
                    chapterUrl: "tag.a@href"
                ),
                ruleContent: ContentRule(
                    content: "id.content@text"
                )
            )
        ]
    }

    static func demoBook() -> BookshelfBook {
        let chapters: [ChapterInfo] = demoChapters.enumerated().map { idx, item in
            ChapterInfo(
                index: idx,
                title: item.title,
                url: "\(demoSourceUrl)/book/qingyun/\(idx + 1)"
            )
        }
        return BookshelfBook(
            id: "demo-qingyun-jiange",
            name: "青云剑歌",
            author: "砚书体验示例",
            intro: "这是一个内置的离线体验示例书籍，用于即刻体验砚书（YanBook）的 TextKit 精准排版、仿真/平移/滚动翻页、多主题配色与目录跳转。你可以在书架右上角导入本地 TXT 电子书，或在「书源」页导入自定义书源。",
            kind: "仙侠 · 离线演示",
            coverUrl: nil,
            bookUrl: "\(demoSourceUrl)/book/qingyun",
            tocUrl: "\(demoSourceUrl)/book/qingyun/toc",
            sourceUrl: demoSourceUrl,
            sourceName: "内置离线体验",
            lastChapterTitle: chapters.last?.title,
            chapters: chapters,
            currentChapterIndex: 0,
            currentCharOffset: 0,
            isDemoBook: true
        )
    }

    static func demoChapterBody(at index: Int) -> String? {
        guard demoChapters.indices.contains(index) else { return nil }
        return demoChapters[index].body
    }

    private static let demoChapters: [(title: String, body: String)] = [
        (
            "第一章 暮色青云",
            """
            深秋的暮色顺着青云峰的石阶缓缓垂落，远处的松涛在晚风里起伏不定，仿佛整座山脉都在低声呼吸。
            林砚背着一柄缠满麻布的旧木剑，站在半山腰的观云亭下，抬头望向云海深处那道若隐若现的石门。
            三年前他离开山脚的铁匠铺时，师父只说了一句话：“剑不在锋，而在心静；字不在多，而在意远。”那时他并不明白，只当是老人家临别前的寻常嘱托。
            如今再踏上这九百九十九级青石台阶，指尖拂过石栏上被岁月磨平的刻痕，他忽然听见了风声里夹杂的细微剑鸣。
            “来者何人？”石门阴影处缓步走出一位身着灰袍的执事弟子，腰间玉牌在夕阳下泛着微光。
            林砚抱拳行礼，声音平稳：“山下清河镇林砚，特来赴三年之约。”
            灰袍弟子微微一怔，仔细打量了他片刻，随后侧身让开道路，笑道：“原来是陆长老记挂的那位小友。请随我来，今晚山顶有夜雨，正好煮茶论剑。”
            两人拾级而上，云雾渐渐将身后的万家灯火遮蔽。林砚回头看了一眼，心头却前所未有地清明。从这一刻起，他真正踏入了那个只在说书人口中听过的辽阔江湖。
            """
        ),
        (
            "第二章 听雨剑阁",
            """
            入夜后，细雨果然如期而至，敲打在听雨剑阁的青瓦上，发出清脆而绵密的声响。
            阁内炭火正旺，铜壶里的山泉水咕嘟作响，白雾顺着壶嘴袅袅升起。陆长老并未穿宗门礼服，只是一袭洗得发白的青衫，正低头擦拭着一枚古旧的剑穗。
            “这三年，你在山下挥了多少次剑？”陆长老没有抬头，语气平和得像在问今晚的晚饭。
            “每日晨昏各三百次，风雨无阻。”林砚答道。
            “可有觉得枯燥？”
            “第一年觉得枯燥，第二年觉得手腕发沉，到了第三年秋天，忽然觉得每一剑落下去，风的走向都不一样了。”
            陆长老这才抬起眼，目光如秋水般澄澈，微微颔首：“不错。世人学剑，总急着求快、求狠、求奇招，却忘了最根本的‘稳’字。你能把最笨的功夫熬过三年，便算入了门。”
            他伸手指向窗外雨幕：“明早卯时，去后山竹林。若能在百息之内，不沾一滴雨水走出竹阵，我便传你青云十三剑的第一式——惊蛰。”
            窗外雨声渐急，烛火轻轻摇曳。林砚握紧了身旁的麻布木剑，眼中闪过一抹跃跃欲试的光彩。
            """
        ),
        (
            "第三章 竹林惊蛰",
            """
            卯时的后山雾气极重，翠绿的竹叶上挂满晶莹的水珠，微风一吹，便簌簌落下，宛如一场无声的剑雨。
            林砚深吸一口带着竹香的冷空气，解下缠绕在木剑上的麻布，一步踏入竹阵之中。
            刚走三步，头顶一根翠竹忽地轻颤，数十滴水珠呈扇形倾泻而下。他脚尖轻点地面，身形斜掠半尺，木剑顺势横扫，竟用剑风将逼近眉心的几滴水珠轻轻推开。
            越往竹林深处，竹影交错得越密，四周几乎没有落脚的空隙。水珠从四面八方坠落，稍有迟疑便会衣衫尽湿。
            林砚渐渐放空了杂念，不再刻意去算每一滴水珠的轨迹，而是凭着三年来日复一日磨出的本能去感受空气的流动。呼吸与脚步合拍，剑势随风而转。
            一息、十息、五十息……
            当他踏出竹林边缘的最后一块青石时，朝阳恰好刺破云层，洒下万道金光。
            站在石碑旁的陆长老端着茶盏，看了看他干爽如初的衣襟，嘴角难得地扬起一丝笑意：“八十七息。看来这壶明前茶，今天得赏你一杯了。”
            """
        ),
        (
            "第四章 万卷书阁",
            """
            青云宗的藏书阁建在西峰峭壁之上，共分七层，收录了天下各派的剑谱、游记与风物志。
            林砚领了执事令牌，推开沉重的楠木大门，扑面而来的是淡淡的墨香与松烟气息。阳光透过高大的雕花窗棂斜照进来，尘埃在光柱里缓缓旋转。
            阁中极静，只有偶尔翻动书页的沙沙声。
            他在三层角落找到了一卷泛黄的《山海剑游录》，里面不仅记载了各地名山大川的地理风貌，还夹着前人留下的批注：有的写着某处秘境的机关解法，有的只是随手记下一句“某年秋夜，于江南饮酒，月色极佳”。
            读着这些跨越百年的只言片语，林砚忽然明白，所谓修行并不只是闭门苦练，更是透过前人的眼睛去看更广阔的世界。
            正如一本好书、一方好源，只要推开那扇门，万里江山便尽在掌中。
            """
        ),
        (
            "第五章 启程远行",
            """
            春风吹绿青云峰时，林砚收拾好了行囊。
            包袱里装着几件换洗衣物、一壶清茶、那卷抄录好的游记，还有一柄陆长老亲手赠予的青霜剑。
            山门之外，云海翻涌，一条蜿蜒的山道通向远方的平原与古城。
            “此去江湖路远，切记莫忘初心。”陆长老站在石门前送别。
            林砚郑重一礼，转身大步下山。晨风拂起他的衣角，腰间长剑轻鸣，仿佛在回应远方未知的旅途。
            （内置演示章节至此完结。你可以点击底部「书源」标签，导入 Legado 3.0 JSON 或香色闺阁 .xbs 书源，开始畅读海量网络小说！）
            """
        )
    ]
}
