import SwiftUI
import WhatDoStyle
import WhatDoFeatures

struct SignInView: View {
  @Bindable var model: SignInModel

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      Text("WhatDo").font(.largeTitle.bold())
      Text("Sign in to your WhatDo server. It opens in your browser, where you sign in with GitHub and allow this device.")
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
      TextField("Server", text: $model.serverText, prompt: Text("https://whatdo.example.com"))
        .textFieldStyle(.roundedBorder)
        .textContentType(.URL)
        .autocorrectionDisabled()
        #if os(iOS)
          .keyboardType(.URL)
          .textInputAutocapitalization(.never)
        #endif
        .onSubmit { Task { await model.signInButtonTapped() } }
      if let error = model.error {
        Text(error).foregroundStyle(Palette.danger).fixedSize(horizontal: false, vertical: true)
      }
      HStack {
        Spacer()
        if model.isSigningIn { ProgressView().controlSize(.small) }
        Button("Sign In") { Task { await model.signInButtonTapped() } }
          .keyboardShortcut(.defaultAction)
          .disabled(!model.canSignIn)
      }
    }
    .padding(32)
    .frame(maxWidth: 440)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }
}
