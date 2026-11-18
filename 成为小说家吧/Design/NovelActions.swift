import SwiftUI

/// Shared context actions for every novel card/row in the app.
struct NovelContextActions: View {
    let novel: Novel
    @Environment(AppEnvironment.self) private var app
    @Environment(\.openURL) private var openURL

    var body: some View {
        Button {
            app.addToShelf(novel)
        } label: {
            Label(app.library.contains(novel.code) ? "已在书架" : "加入书架", systemImage: "books.vertical")
        }
        .disabled(app.library.contains(novel.code))

        Button {
            app.openReader(novel: novel, chapterIndex: 1, pageIndex: 0)
        } label: {
            Label("开始阅读", systemImage: "book")
        }

        Divider()

        Button {
            openURL(novel.webURL)
        } label: {
            Label("在浏览器打开", systemImage: "safari")
        }
    }
}
