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
            // Never force chapter 1: `openReader` resumes from the shelf record,
            // and `addIfNeeded` seeds a brand-new entry at chapter 1 / page 0.
            // Passing an explicit index here used to overwrite a saved position
            // with page 0 of chapter 1 for books already being read.
            app.openReader(novel: novel)
        } label: {
            Label(app.library.contains(novel.code) ? "继续阅读" : "开始阅读", systemImage: "book")
        }

        Divider()

        Button {
            openURL(novel.webURL)
        } label: {
            Label("在浏览器打开", systemImage: "safari")
        }
    }
}
