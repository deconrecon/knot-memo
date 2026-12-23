import Foundation
import Testing
@testable import KnotCore

@Suite("Attachment links")
struct AttachmentLinksTests {
    @Test("`#` belongs to the file name unless it follows a file extension")
    func hashInFileNames() {
        // Written by versions that only encoded spaces.
        #expect(AttachmentLinks.referencedPaths(in: "![](../assets/2026-12/issue#12.png)") == ["assets/2026-12/issue#12.png"])
        #expect(AttachmentLinks.imageLinks(in: "![](../assets/2026-12/C#%20图.png)").map(\.path) == ["assets/2026-12/C# 图.png"])
        // A real fragment.
        #expect(AttachmentLinks.referencedPaths(in: "[合同](../assets/2026-12/合同.pdf#page=3)") == ["assets/2026-12/合同.pdf"])
        // What this version writes.
        let encoded = AttachmentLinks.encodePath("assets/2026-12/issue#12 (终版).png")
        #expect(AttachmentLinks.referencedPaths(in: "![](../\(encoded))") == ["assets/2026-12/issue#12 (终版).png"])
    }

    @Test("Link titles are not part of the path")
    func linkTitles() {
        #expect(AttachmentLinks.referencedPaths(in: #"![](../assets/2026-12/图.png "说明")"#) == ["assets/2026-12/图.png"])
        #expect(AttachmentLinks.imageLinks(in: "![](<../assets/2026-12/a b.png> 'x')").map(\.path) == ["assets/2026-12/a b.png"])
    }

    @Test("Renaming an attachment keeps prefixes, fragments and titles")
    func rewriting() {
        let renames = ["assets/2026-12/图.png": "assets/2026-12/图 (2).png", "assets/2026-12/issue#1.pdf": "assets/2026-12/issue#1 (2).pdf"]
        let markdown = """
        ![](../assets/2026-12/图.png "说明") 和 [原文](./assets/2026-12/图.png#局部)
        [旧写法](../assets/2026-12/issue#1.pdf)，别的图 ![](../assets/2026-12/别的.png)
        """
        #expect(AttachmentLinks.rewritingAssetLinks(in: markdown, renames: renames) == """
        ![](../assets/2026-12/图%20%282%29.png "说明") 和 [原文](./assets/2026-12/图%20%282%29.png#局部)
        [旧写法](../assets/2026-12/issue%231%20%282%29.pdf)，别的图 ![](../assets/2026-12/别的.png)
        """)
    }

    @Test("markdownLink formats image and file links with escaped labels and encoded paths")
    func markdownLinkFormatting() {
        let img = AttachmentRef(
            relativePath: "assets/2026-12/截图 (1).png",
            originalFilename: "截图 [1].png"
        )
        let pdf = AttachmentRef(
            relativePath: "assets/2026-12/报价单 #2.pdf",
            originalFilename: "报价单.pdf"
        )
        #expect(AttachmentLinks.markdownLink(to: img) == #"![截图 \[1\].png](../assets/2026-12/截图%20%281%29.png)"#)
        #expect(AttachmentLinks.markdownLink(to: pdf) == "[报价单.pdf](../assets/2026-12/报价单%20%232.pdf)")
    }

    @Test("naming appends localized attachment list after text and handles empty text or empty list")
    func namingFormatting() {
        let a = AttachmentRef(relativePath: "assets/2026-12/a.png", originalFilename: "a.png")
        let b = AttachmentRef(relativePath: "assets/2026-12/b.pdf", originalFilename: "b.pdf")

        #expect(AttachmentLinks.naming([], after: "原样文字", language: .zhHans) == "原样文字")
        #expect(AttachmentLinks.naming([], after: "", language: .en) == "")

        #expect(AttachmentLinks.naming([a, b], after: "下午三点", language: .zhHans) == "下午三点（附件：a.png、b.pdf）")
        #expect(AttachmentLinks.naming([a, b], after: "   ", language: .zhHans) == "（附件：a.png、b.pdf）")

        #expect(AttachmentLinks.naming([a, b], after: "3 PM", language: .en) == "3 PM (attachments: a.png, b.pdf)")
        #expect(AttachmentLinks.naming([a, b], after: "", language: .en) == "(attachments: a.png, b.pdf)")
    }
}
