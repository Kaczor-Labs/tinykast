import SwiftUI

/// The one click that makes a double-click in Finder open the editor.
struct EditorDefaultAppRow: View {
    @State private var isDefault = EditorDefaultApp.isDefault()

    var body: some View {
        LabeledContent {
            Button {
                Task {
                    await EditorDefaultApp.claim()
                    isDefault = EditorDefaultApp.isDefault()
                }
            } label: {
                Text("Make Default", tableName: "Tinykast")
            }
            .disabled(isDefault)
        } label: {
            Text("Open .md and .txt files from Finder", tableName: "Tinykast")
            if isDefault {
                Text("Finder opens them in this editor.", tableName: "Tinykast")
            } else {
                Text("Another app opens them now.", tableName: "Tinykast")
            }
        }
    }
}
