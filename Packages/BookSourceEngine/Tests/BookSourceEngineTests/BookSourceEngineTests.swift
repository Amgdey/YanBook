import XCTest
import Compression
@testable import BookSourceEngine

final class BookSourceEngineTests: XCTestCase {

    // MARK: - HTML + CSS + Legado Default Rules

    func testLegadoSearchDetailTocAndContentParsing() {
        let searchHTML = """
        <html><body>
          <div class="search-list">
            <div class="bookbox">
              <h4 class="bookname"><a href="/book/1001/">凡人修仙传</a></h4>
              <div class="author">作者：忘语</div>
              <p class="intro">一个普通山村穷小子，偶然之下，跨入到一个江湖小门派。</p>
              <img class="cover" data-src="/covers/1001.jpg" />
            </div>
            <div class="bookbox">
              <h4 class="bookname"><a href="/book/1002/">诡秘之主</a></h4>
              <div class="author">作者：爱潜水的乌贼</div>
              <p class="intro">蒸汽与机械的浪潮中，谁能触及非凡？</p>
              <img class="cover" data-src="/covers/1002.jpg" />
            </div>
          </div>
        </body></html>
        """

        let source = BookSource(
            bookSourceUrl: "https://example-novel.test",
            bookSourceName: "示例书源",
            searchUrl: "/search?q={{key}}",
            ruleSearch: SearchRule(
                bookList: "class.bookbox",
                name: "class.bookname@tag.a@text",
                author: "class.author@text##作者：",
                intro: "class.intro@text",
                bookUrl: "class.bookname@tag.a@href",
                coverUrl: "class.cover@data-src"
            ),
            ruleToc: TocRule(
                chapterList: "id.chapter-list@tag.dd!0:1",
                chapterName: "tag.a@text",
                chapterUrl: "tag.a@href"
            ),
            ruleContent: ContentRule(
                content: "id.content@text##广告文本.*"
            )
        )

        let service = BookSourceService()
        let results = service.parseSearchResults(
            html: searchHTML,
            baseUrl: "https://example-novel.test/search?q=test",
            source: source,
            rule: source.ruleSearch!
        )

        XCTAssertEqual(results.count, 2)
        XCTAssertEqual(results[0].name, "凡人修仙传")
        XCTAssertEqual(results[0].author, "忘语")
        XCTAssertEqual(results[0].bookUrl, "https://example-novel.test/book/1001/")
        XCTAssertEqual(results[0].coverUrl, "https://example-novel.test/covers/1001.jpg")

        // Test TOC with exclusion `!0:1`
        let tocHTML = """
        <dl id="chapter-list">
          <dd><a href="/notice">最新公告（应跳过）</a></dd>
          <dd><a href="/book/1001/1.html">第一章 七玄门</a></dd>
          <dd><a href="/book/1001/2.html">第二章 墨大夫</a></dd>
        </dl>
        """
        let chapters = service.parseChapterList(html: tocHTML, baseUrl: "https://example-novel.test/book/1001/", rule: source.ruleToc!)
        XCTAssertEqual(chapters.count, 2)
        XCTAssertEqual(chapters[0].title, "第一章 七玄门")
        XCTAssertEqual(chapters[0].url, "https://example-novel.test/book/1001/1.html")

        // Test Content with `<br>` + regex cleanup
        let contentHTML = """
        <div id="content">
          韩立睁开双眼，四周一片寂静。<br><br>
          远处的山峰笼罩在薄雾之中。<br>
          广告文本：请记住本站域名
        </div>
        """
        let content = service.parseChapterContent(
            html: contentHTML,
            baseUrl: "https://example-novel.test/book/1001/1.html",
            title: "第一章 七玄门",
            rule: source.ruleContent!
        )
        XCTAssertTrue(content.body.contains("韩立睁开双眼"))
        XCTAssertTrue(content.body.contains("远处的山峰笼罩在薄雾之中"))
        XCTAssertFalse(content.body.contains("广告文本"))
    }

    // MARK: - XPath, CSS, JSONPath & JS Engine

    func testXPathAndJSONPathAndJavaScriptRules() {
        let html = """
        <div class="card"><a href="/b/99" title="大奉打更人"><span>大奉打更人</span></a></div>
        """
        let analyzer = RuleAnalyzer(content: html, baseUrl: "https://site.test")

        XCTAssertEqual(analyzer.getString("@XPath://div[@class='card']/a/@title"), "大奉打更人")
        XCTAssertEqual(analyzer.getString("@css:div.card > a@href", isUrl: true), "https://site.test/b/99")
        XCTAssertEqual(analyzer.getString("class.card@tag.a@text@js:result + '（精校版）'"), "大奉打更人（精校版）")

        let jsonStr = """
        {"data":{"books":[{"name":"雪中悍刀行","author":"烽火戏诸侯","id":42}]}}
        """
        let jsonAnalyzer = RuleAnalyzer(content: jsonStr, baseUrl: "https://api.test")
        let items = jsonAnalyzer.getElements("$.data.books[*]")
        XCTAssertEqual(items.count, 1)
        let itemAnalyzer = RuleAnalyzer(context: items[0], baseUrl: "https://api.test")
        XCTAssertEqual(itemAnalyzer.getString("$.name"), "雪中悍刀行")
        XCTAssertEqual(itemAnalyzer.getString("$.author"), "烽火戏诸侯")
    }

    // MARK: - Xiangse Guige (.xbs / JSON) Import & Conversion

    func testXiangseJSONAndCompressedXBSImport() throws {
        let xiangseJSON = """
        {
          "https://xbs-demo.test": {
            "sourceName": "香色示例书源",
            "sourceUrl": "https://xbs-demo.test",
            "enable": true,
            "searchBook": {
              "requestInfo": "/s?wd=%keyWord&p=%pageIndex",
              "list": "//div[@class='item']",
              "bookName": "//h3/a/text()",
              "author": "//span[@class='author']/text()",
              "detailUrl": "//h3/a/@href"
            },
            "chapters": {
              "list": "//ul[@id='toc']/li/a",
              "title": "//text()",
              "url": "//@href"
            },
            "chapterContent": {
              "content": "//div[@id='chapter-body']/text()"
            }
          }
        }
        """

        // 1. Direct JSON import
        let report1 = try SourceImporter.importText(xiangseJSON)
        XCTAssertEqual(report1.format, .xiangseJSON)
        XCTAssertEqual(report1.sources.count, 1)
        let converted = report1.sources[0]
        XCTAssertEqual(converted.bookSourceName, "香色示例书源")
        XCTAssertEqual(converted.searchUrl, "https://xbs-demo.test/s?wd={{key}}&p={{page}}")
        XCTAssertEqual(converted.ruleSearch?.bookList, "//div[@class='item']")
        XCTAssertEqual(converted.ruleContent?.content, "//div[@id='chapter-body']/text()")

        // 2. Zlib-compressed .xbs binary import
        let rawData = Data(xiangseJSON.utf8)
        var compressed = [UInt8](repeating: 0, count: rawData.count + 128)
        let compSize = rawData.withUnsafeBytes { srcPtr -> Int in
            compression_encode_buffer(
                &compressed, compressed.count,
                srcPtr.bindMemory(to: UInt8.self).baseAddress!, rawData.count,
                nil, COMPRESSION_ZLIB
            )
        }
        XCTAssertGreaterThan(compSize, 0)
        var xbsPayload = Data([0x78, 0x9C]) // zlib header
        xbsPayload.append(contentsOf: compressed.prefix(compSize))

        let report2 = try SourceImporter.importData(xbsPayload)
        XCTAssertEqual(report2.format, .xiangseXBS)
        XCTAssertEqual(report2.sources.count, 1)
        XCTAssertEqual(report2.sources[0].bookSourceName, "香色示例书源")
    }

    func testXiangseXXTEAXBSImportAndPipeJSRules() throws {
        // Real-world 香色闺阁 schema: name-keyed dict, `chapterList`, string weight/enable,
        // `%@keyWord`, `requestParamsEncode`, and `|@js: return ...;`
        let xbsJSON = """
        {
          "FZ-零点小说": {
            "sourceName": "FZ-零点小说",
            "sourceUrl": "https://www.00ksw.com/",
            "enable": "1",
            "weight": "9000",
            "searchBook": {
              "requestInfo": "search.php?keyword=%@keyWord&page=%@pageIndex",
              "requestParamsEncode": "2147485234",
              "list": "//table[@id='author']/tr",
              "bookName": "//td[1]/a",
              "author": "//td[3]",
              "detailUrl": "//td[1]/a/@href"
            },
            "chapterList": {
              "list": "//div[@class='ml_list']/ul/li",
              "title": "//a",
              "url": "//a/@href"
            },
            "chapterContent": {
              "content": "//div[@class='articlecontent']|@js:\\nreturn result.replace('广告', '');"
            }
          }
        }
        """

        let encrypted = SourceImporter.encryptXiangseXBS(Data(xbsJSON.utf8))
        let report = try SourceImporter.importData(encrypted)
        XCTAssertEqual(report.format, .xiangseXBS)
        XCTAssertEqual(report.sources.count, 1)

        let src = report.sources[0]
        XCTAssertEqual(src.bookSourceName, "FZ-零点小说")
        XCTAssertTrue(src.enabled)
        XCTAssertEqual(src.weight, 9000)
        XCTAssertEqual(src.ruleToc?.chapterList, "//div[@class='ml_list']/ul/li")
        XCTAssertTrue(src.searchUrl?.contains("keyword={{key}}&page={{page}}") == true)
        XCTAssertTrue(src.searchUrl?.contains("gb18030") == true)

        // Verify `|@js:` with top-level `return` works in RuleAnalyzer
        let html = "<div class='articlecontent'>第一段正文。广告</div>"
        let analyzer = RuleAnalyzer(content: html, baseUrl: "https://www.00ksw.com/")
        let body = analyzer.getString(src.ruleContent?.content)
        XCTAssertEqual(body, "第一段正文。")
    }

    // MARK: - GBK Encoding / Decoding

    func testGBKEncodingAndDecoding() {
        let gbkEncoded = SourceHTTPClient.percentEncode("修仙", charset: "GBK")
        // "修仙" in GBK is D0 DE CF C9
        XCTAssertEqual(gbkEncoded, "%D0%DE%CF%C9")

        let gbkBytes = Data([0xD0, 0xDE, 0xCF, 0xC9])
        let decoded = SourceHTTPClient.decodeText(data: gbkBytes, preferredCharset: "GBK", contentType: nil)
        XCTAssertEqual(decoded, "修仙")
    }

    // MARK: - Search URL (POST JSON, Whitespace Options, @js:, Shorthand a.0)

    func testSearchRequestBuilderAndShorthandRules() throws {
        let client = SourceHTTPClient()

        // 1. POST JSON body should keep raw Chinese characters, NOT percent-encode them
        let jsonRule = "/api/search, { \"method\": \"POST\", \"body\": \"{\\\"keyword\\\":\\\"{{key}}\\\",\\\"page\\\":{{page}}}\" }"
        let (jsonReq, _) = try client.buildRequest(
            urlRule: jsonRule,
            baseUrl: "https://api.example.test#备注",
            keyword: "凡人修仙传",
            page: 2
        )
        XCTAssertEqual(jsonReq.url?.absoluteString, "https://api.example.test/api/search")
        XCTAssertEqual(jsonReq.httpMethod, "POST")
        let bodyText = String(data: jsonReq.httpBody ?? Data(), encoding: .utf8)
        XCTAssertEqual(bodyText, "{\"keyword\":\"凡人修仙传\",\"page\":2}")

        // 2. Dynamic @js: searchUrl
        let jsRule = "@js:baseUrl + '/s/' + encodeURIComponent(key) + '/' + page"
        let (jsReq, _) = try client.buildRequest(
            urlRule: jsRule,
            baseUrl: "https://js.example.test",
            keyword: "诡秘",
            page: 1
        )
        XCTAssertEqual(jsReq.url?.absoluteString, "https://js.example.test/s/%E8%AF%A1%E7%A7%98/1")

        // 3. Shorthand `a.0@text` / `td.1@text`
        let rowHTML = "<tr><td><a href='/1'>第一本书</a></td><td>作者甲</td></tr>"
        let analyzer = RuleAnalyzer(content: rowHTML, baseUrl: "https://site.test")
        XCTAssertEqual(analyzer.getString("a.0@text"), "第一本书")
        XCTAssertEqual(analyzer.getString("td.1@text"), "作者甲")
    }

    func testTextSanitizerRemovesLiteralNewlinesAndBrTags() {
        let dirty = "穿越不是请客吃饭。\\n江南妩媚，壮志常销。br/自古南朝势弱<br/>&nbsp;英雄气促。<p>下一段</p>"
        let cleaned = TextSanitizer.clean(dirty)
        XCTAssertEqual(cleaned, "穿越不是请客吃饭。\n江南妩媚，壮志常销。\n自古南朝势弱\n英雄气促。\n下一段")
    }

    func testChapterListNormalizationFixesDuplicatesPrefixAndReversedOrder() {
        // Case 1: Leading "最新章节" + duplicates
        let messy: [(String, String)] = [
            ("第516章 最新", "https://s.test/516"),
            ("第515章 次新", "https://s.test/515"),
            ("第514章 预告", "https://s.test/514-dup"),
            ("第1章 开篇", "https://s.test/1"),
            ("第2章 进阶", "https://s.test/2"),
            ("第515章 次新", "https://s.test/515"),
            ("第516章 最新", "https://s.test/516")
        ]
        let cleaned1 = BookSourceService.normalizeChapterOrder(messy)
        XCTAssertEqual(cleaned1.map(\.title), ["第1章 开篇", "第2章 进阶", "第515章 次新", "第516章 最新"])

        // Case 2: Fully reversed Chinese numerals TOC
        let reversed: [(String, String)] = [
            ("第四章 终局", "https://s.test/4"),
            ("第三章 转折", "https://s.test/3"),
            ("第二章 发展", "https://s.test/2"),
            ("第一章 起步", "https://s.test/1")
        ]
        let cleaned2 = BookSourceService.normalizeChapterOrder(reversed)
        XCTAssertEqual(cleaned2.map(\.title), ["第一章 起步", "第二章 发展", "第三章 转折", "第四章 终局"])
    }

    func testComicChapterImageExtraction() {
        let html = """
        <div class="comic-list">
          <img data-original="/pics/001.jpg" src="/loading.gif" />
          <img data-src="//cdn.comic.test/pics/002.webp" />
          <img src="https://cdn.comic.test/pics/003.png" />
        </div>
        """
        let service = BookSourceService()
        let content = service.parseChapterContent(
            html: html,
            baseUrl: "https://comic.test/ch/1",
            title: "第一话",
            rule: ContentRule(content: "//div[@class='comic-list']"),
            isImageSource: true
        )
        XCTAssertTrue(content.isImageChapter)
        XCTAssertEqual(content.imageUrls, [
            "https://comic.test/pics/001.jpg",
            "https://cdn.comic.test/pics/002.webp",
            "https://cdn.comic.test/pics/003.png"
        ])
    }
}
