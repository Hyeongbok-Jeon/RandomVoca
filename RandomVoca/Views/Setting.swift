//
//  Setting.swift
//  RandomVoca
//
//  Created by Hyeongbok Jeon on 5/11/25.
//

import SwiftUI
import FirebaseAuth
import AuthenticationServices
import CryptoKit
import FirebaseFirestore

/// 탈퇴 중 잠시 보관하는 단어 그룹
private struct GroupBackup {
  let id: String
  let data: [String: Any]
  let words: [(id: String, data: [String: Any])]
}

/// 탈퇴 전 Apple 본인 확인
@MainActor
final class AppleReauth: NSObject, ASAuthorizationControllerDelegate {
  private var continuation: CheckedContinuation<ASAuthorizationAppleIDCredential, Error>?

  func request(hashedNonce: String) async throws -> ASAuthorizationAppleIDCredential {
    try await withCheckedThrowingContinuation { continuation in
      self.continuation = continuation
      let request = ASAuthorizationAppleIDProvider().createRequest()
      request.nonce = hashedNonce
      let controller = ASAuthorizationController(authorizationRequests: [request])
      controller.delegate = self
      controller.performRequests()
    }
  }

  func authorizationController(controller: ASAuthorizationController, didCompleteWithAuthorization authorization: ASAuthorization) {
    if let credential = authorization.credential as? ASAuthorizationAppleIDCredential {
      continuation?.resume(returning: credential)
    } else {
      continuation?.resume(throwing: ASAuthorizationError(.failed))
    }
    continuation = nil
  }

  func authorizationController(controller: ASAuthorizationController, didCompleteWithError error: Error) {
    continuation?.resume(throwing: error)
    continuation = nil
  }
}

struct Setting: View {
  @State private var isLoggedIn = false
  @State private var currentNonce: String?
  @State private var showConflictDialog = false
  @State private var pendingCredential: AuthCredential? = nil
  @State private var showAppleRestoreAlert = false
  @State private var showDeleteConfirmAlert = false
  @State private var showDeleteFailedAlert = false
  @State private var isDeletingAccount = false
  @State private var appleReauth = AppleReauth()
  @EnvironmentObject var modelData: ModelData

  var body: some View {
    NavigationStack {
      Form {
        Section(header: Text("계정")) {
          if isLoggedIn {
            Text("Apple 계정으로 로그인됨")
              .foregroundColor(.green)
            
            Button("로그아웃") {
              logoutAndCloneFromAppleUID()
            }
            
            Button("계정 탈퇴", role: .destructive) {
              showDeleteConfirmAlert = true
            }
            .disabled(isDeletingAccount)
          } else {
            SignInWithAppleButton(.signIn, onRequest: { request in
              let nonce = randomNonceString()
              currentNonce = nonce
              request.requestedScopes = [.fullName, .email]
              request.nonce = sha256(nonce)
            }, onCompletion: { result in
              switch result {
              case .success(let authResults):
                if let appleIDCredential = authResults.credential as? ASAuthorizationAppleIDCredential {
                  guard let nonce = currentNonce else {
                    fatalError("Invalid state: A login callback was received, but no login request was sent.")
                  }
                  guard let appleIDToken = appleIDCredential.identityToken,
                        let idTokenString = String(data: appleIDToken, encoding: .utf8) else {
                    print("Unable to fetch identity token")
                    return
                  }

                  let credential = OAuthProvider.credential(
                    providerID: .apple,                // ✅ 여기!
                    idToken: idTokenString,
                    rawNonce: nonce,
                    accessToken: nil
                  )

                  if let user = Auth.auth().currentUser {
                    user.link(with: credential) { authResult, error in
                      if let error = error as NSError?,
                         error.code == AuthErrorCode.credentialAlreadyInUse.rawValue {

                        print("⚠️ 이미 연동된 Apple 계정 → 그냥 로그인 시도")
                        
                        if let updatedCredential = error.userInfo[AuthErrorUserInfoUpdatedCredentialKey] as? AuthCredential {
                          print("⚠️ 이미 연동된 Apple 계정 → 로그인 여부 확인 필요")
                          pendingCredential = updatedCredential
                          showAppleRestoreAlert = true
                        } else {
                          print("❌ 업데이트된 credential 정보가 없음")
                        }
                      } else if let authResult = authResult {
                        print("✅ Apple 계정으로 익명 계정 link 성공: \(authResult.user.uid)")
                        isLoggedIn = true  // ✅ 여기도 추가
                      } else {
                        print("❌ link 실패: \(error?.localizedDescription ?? "")")
                      }
                    }
                  }
                }
              case .failure(let error):
                print("Authorization failed: \(error.localizedDescription)")
              }
            })
            .signInWithAppleButtonStyle(.black)
            .frame(height: 45)
          }
        }
        
        Section(header: Text("지원")) {
          Button("개발자에게 문의하기") {
            contactDeveloper()
          }
        }
        
        Section {
          Text("앱 버전 \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "Unknown")")
            .foregroundColor(.gray)
        }
        
#if DEBUG
        Section(header: Text("테스트")) {
          // ✅ [로컬 테스트 데이터 저장] 버튼
          Button("로컬 테스트 데이터 저장") {
            let testGroup = VocaGroup(id: UUID(), name: "🔥 테스트 그룹")
            let testWord = Word(
              id: UUID(),
              name: "apple",
              meaning: "사과",
              isKnowWord: true,
              knowTime: 3.22, // ← 빠뜨렸던 부분
              order: 0
            )
            
            let groupKey = "groups"
            let wordKey = "words_\(testGroup.id.uuidString)"
            
            if let encodedGroups = try? JSONEncoder().encode([testGroup]) {
              UserDefaults.standard.set(encodedGroups, forKey: groupKey)
              print("✅ 그룹 저장 완료")
            }
            
            if let encodedWords = try? JSONEncoder().encode([testWord]) {
              UserDefaults.standard.set(encodedWords, forKey: wordKey)
              print("✅ 단어 저장 완료")
            }
          }
          
          // ✅ [로컬 데이터 확인] 버튼
          Button("로컬 데이터 콘솔 출력") {
            let groupKey = "groups"
            if let savedGroupData = UserDefaults.standard.data(forKey: groupKey),
               let decodedGroups = try? JSONDecoder().decode([VocaGroup].self, from: savedGroupData) {
              print("✅ 저장된 그룹들:")
              decodedGroups.forEach { print("- \($0.name) (\($0.id))") }
              
              for group in decodedGroups {
                let wordKey = "words_\(group.id.uuidString)"
                if let wordData = UserDefaults.standard.data(forKey: wordKey),
                   let decodedWords = try? JSONDecoder().decode([Word].self, from: wordData) {
                  print("📚 그룹 \(group.name)의 단어:")
                  decodedWords.forEach { print("  - \($0.name): \($0.meaning)") }
                } else {
                  print("📭 그룹 \(group.name)의 단어 없음")
                }
              }
            } else {
              print("❌ 저장된 그룹 없음")
            }
          }
          Button("계정 탈퇴 후 앱 종료", role: .destructive) {
            deleteAccountAndTerminate()
          }
        }
#endif
      }
      .navigationTitle("설정")
      .navigationBarTitleDisplayMode(.inline)
    }
    .onAppear {
      if let user = Auth.auth().currentUser, !user.isAnonymous {
        isLoggedIn = true
      } else {
        isLoggedIn = false
      }
    }
    .alert("Apple 계정에 기존 데이터가 있습니다", isPresented: $showAppleRestoreAlert) {
      Button("불러오기", role: .none) {
        if let credential = pendingCredential {
          Auth.auth().signIn(with: credential) { result, error in
            if let user = result?.user {
              print("✅ Apple 계정으로 로그인 완료: \(user.uid)")
              isLoggedIn = true
            } else {
              print("❌ 로그인 실패: \(error?.localizedDescription ?? "")")
            }
          }
        }
      }

      Button("취소", role: .cancel) {
        pendingCredential = nil
      }
    } message: {
      Text("Apple 계정에 저장된 데이터로 덮어쓰시겠습니까?\n※ 현재 익명 계정 데이터는 사라집니다.")
    }
    .alert("정말로 계정을 삭제하시겠습니까?", isPresented: $showDeleteConfirmAlert) {
      Button("계정 삭제", role: .destructive) {
        deleteAccountAndData()
      }
      Button("취소", role: .cancel) {}
    } message: {
      Text("Apple 계정 연결은 삭제되고, 단어장은 이 기기에 남습니다.\n계정 삭제는 되돌릴 수 없습니다.")
    }
    .alert("계정을 삭제하지 못했습니다. 다시 시도해 주세요.", isPresented: $showDeleteFailedAlert) {
      Button("확인", role: .cancel) {}
    }
  }

  // 로그아웃 처리
  func signOut() {
    do {
      try Auth.auth().signOut()
      isLoggedIn = false
    } catch {
      print("Sign out failed: \(error.localizedDescription)")
    }
  }
  
  // 난수 생성
  func randomNonceString(length: Int = 32) -> String {
    precondition(length > 0)
    let charset: [Character] =
      Array("0123456789ABCDEFGHIJKLMNOPQRSTUVXYZabcdefghijklmnopqrstuvwxyz-._")
    var result = ""
    var remainingLength = length

    while remainingLength > 0 {
      let randoms: [UInt8] = (0..<16).map { _ in
        var random: UInt8 = 0
        let errorCode = SecRandomCopyBytes(kSecRandomDefault, 1, &random)
        if errorCode != errSecSuccess {
          fatalError("Unable to generate nonce. SecRandomCopyBytes failed with OSStatus \(errorCode)")
        }
        return random
      }

      randoms.forEach { random in
        if remainingLength == 0 {
          return
        }

        if random < charset.count {
          result.append(charset[Int(random)])
          remainingLength -= 1
        }
      }
    }

    return result
  }

  // SHA256 해싱
  func sha256(_ input: String) -> String {
    let inputData = Data(input.utf8)
    let hashedData = SHA256.hash(data: inputData)
    return hashedData.compactMap { String(format: "%02x", $0) }.joined()
  }
  
  /// 계정 탈퇴: Apple 본인 확인 → 단어장 보관 → 원래 데이터·계정 삭제 → 익명 계정에 복사
  func deleteAccountAndData() {
    guard let user = Auth.auth().currentUser else { return }

    Task { @MainActor in
      isDeletingAccount = true
      defer { isDeletingAccount = false }

      var backup: [GroupBackup] = []
      do {
        // 데이터를 지운 뒤 계정 삭제가 거부되지 않도록 먼저 재인증
        let nonce = randomNonceString()
        let apple = try await appleReauth.request(hashedNonce: sha256(nonce))
        guard let tokenData = apple.identityToken,
              let idToken = String(data: tokenData, encoding: .utf8) else {
          showDeleteFailedAlert = true
          return
        }
        let credential = OAuthProvider.credential(providerID: .apple, idToken: idToken, rawNonce: nonce, accessToken: nil)
        try await user.reauthenticate(with: credential)

        backup = try await fetchUserData(uid: user.uid)
        saveLocalBackup(backup) // 중간에 끊기면 다음 실행 때 복구됨
        try await deleteUserData(backup, uid: user.uid)

        if let codeData = apple.authorizationCode,
           let code = String(data: codeData, encoding: .utf8) {
          try? await Auth.auth().revokeToken(withAuthorizationCode: code)
        }
        try await user.delete()
        isLoggedIn = false

        let anonymous = try await Auth.auth().signInAnonymously()
        restoreUserData(backup, uid: anonymous.user.uid)
        removeLocalData()

        modelData.selectedGroup = nil
        modelData.words = []
        modelData.fetchGroups()
      } catch ASAuthorizationError.canceled {
        print("🛑 탈퇴 취소")
      } catch {
        print("❌ 계정 삭제 실패: \(error.localizedDescription)")
        // 계정이 남아 있으면 지운 데이터를 되돌림
        if let current = Auth.auth().currentUser, !backup.isEmpty {
          restoreUserData(backup, uid: current.uid)
          removeLocalData()
        }
        showDeleteFailedAlert = true
      }
    }
  }

  private func fetchUserData(uid: String) async throws -> [GroupBackup] {
    let ref = Firestore.firestore().collection("users").document(uid).collection("groups")
    var result: [GroupBackup] = []
    for group in try await ref.getDocuments(source: .server).documents {
      let words = try await group.reference.collection("words").getDocuments(source: .server)
      result.append(GroupBackup(
        id: group.documentID,
        data: group.data(),
        words: words.documents.map { (id: $0.documentID, data: $0.data()) }
      ))
    }
    return result
  }

  private func deleteUserData(_ groups: [GroupBackup], uid: String) async throws {
    let userRef = Firestore.firestore().collection("users").document(uid)
    for group in groups {
      let groupRef = userRef.collection("groups").document(group.id)
      for word in group.words {
        try await groupRef.collection("words").document(word.id).delete()
      }
      try await groupRef.delete()
    }
    try await userRef.delete()
  }

  /// 오프라인이어도 Firestore가 보관했다가 전송함
  private func restoreUserData(_ groups: [GroupBackup], uid: String) {
    let userRef = Firestore.firestore().collection("users").document(uid)
    userRef.setData(["createdAt": FieldValue.serverTimestamp()])
    for group in groups {
      let groupRef = userRef.collection("groups").document(group.id)
      groupRef.setData(group.data)
      for word in group.words {
        groupRef.collection("words").document(word.id).setData(word.data)
      }
    }
  }

  /// 앱 시작 시의 로컬 데이터 업로드가 읽을 수 있는 형식으로 저장
  private func saveLocalBackup(_ backup: [GroupBackup]) {
    removeLocalData()
    var groups: [VocaGroup] = []
    for item in backup {
      guard let groupID = UUID(uuidString: item.id) else { continue }
      groups.append(VocaGroup(id: groupID, name: item.data["name"] as? String ?? ""))
      let words = item.words.enumerated().map { index, word in
        Word(
          id: UUID(uuidString: word.id) ?? UUID(),
          name: word.data["name"] as? String ?? "",
          meaning: word.data["meaning"] as? String ?? "",
          isKnowWord: word.data["isKnowWord"] as? Bool ?? false,
          knowTime: word.data["knowTime"] as? Double ?? 0,
          order: word.data["order"] as? Int ?? index
        )
      }
      if let data = try? JSONEncoder().encode(words) {
        UserDefaults.standard.set(data, forKey: "words_\(groupID.uuidString)")
      }
    }
    if let data = try? JSONEncoder().encode(groups) {
      UserDefaults.standard.set(data, forKey: "groups")
    }
  }

  private func removeLocalData() {
    for key in UserDefaults.standard.dictionaryRepresentation().keys
    where key == "groups" || key.hasPrefix("words_") {
      UserDefaults.standard.removeObject(forKey: key)
    }
  }
  
  func checkServerDataExists(uid: String, completion: @escaping (Bool) -> Void) {
    let ref = Firestore.firestore().collection("users").document(uid).collection("groups")
    ref.getDocuments { snapshot, error in
      if let docs = snapshot?.documents, !docs.isEmpty {
        completion(true)
      } else {
        completion(false)
      }
    }
  }
  
  func logoutAndCloneFromAppleUID() {
    guard let oldUID = Auth.auth().currentUser?.uid else {
      print("❌ 현재 로그인된 사용자가 없음")
      return
    }

    do {
      try Auth.auth().signOut()
      print("✅ 로그아웃 완료")

      Auth.auth().signInAnonymously { result, error in
        guard let newUID = result?.user.uid, error == nil else {
          print("❌ 익명 로그인 실패: \(error?.localizedDescription ?? "")")
          return
        }

        print("✅ 익명 로그인 완료: \(newUID)")
        cloneData(from: oldUID, to: newUID)
        isLoggedIn = false
      }
    } catch {
      print("❌ 로그아웃 실패: \(error.localizedDescription)")
    }
  }

  func cloneData(from oldUID: String, to newUID: String) {
    let db = Firestore.firestore()

    let sourceRef = db.collection("users").document(oldUID).collection("groups")
    let targetRef = db.collection("users").document(newUID).collection("groups")

    sourceRef.getDocuments { snapshot, error in
      guard let docs = snapshot?.documents, error == nil else {
        print("❌ 기존 그룹 데이터 불러오기 실패: \(error?.localizedDescription ?? "")")
        return
      }

      for doc in docs {
        let data = doc.data()
        let groupID = doc.documentID

        targetRef.document(groupID).setData(data) { error in
          if let error = error {
            print("❌ 그룹 \(groupID) 복사 실패: \(error.localizedDescription)")
          } else {
            print("✅ 그룹 \(groupID) 복사 완료")
          }
        }

        // 단어(word) 컬렉션도 복사
        let wordSource = sourceRef.document(groupID).collection("words")
        let wordTarget = targetRef.document(groupID).collection("words")

        wordSource.getDocuments { wordSnapshot, error in
          guard let wordDocs = wordSnapshot?.documents else { return }
          for wordDoc in wordDocs {
            wordTarget.document(wordDoc.documentID).setData(wordDoc.data())
          }
        }
      }
    }
  }
  
  func deleteAccountAndTerminate() {
    guard let user = Auth.auth().currentUser else { return }

    user.delete { error in
      if let error = error {
        print("❌ 계정 삭제 실패: \(error.localizedDescription)")
      } else {
        print("✅ 계정 삭제 완료 → 앱 종료")
        // 앱 강제 종료 (테스트용)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
          fatalError("앱을 종료합니다 (테스트용 강제 종료)")
        }
      }
    }
  }
  
  func contactDeveloper() {
    let email = "monomer.verb-7p@icloud.com"
    let subject = String(localized: "랜덤보카 문의사항")
    let body = """
    \(String(localized: "아래에 문의 내용을 작성해 주세요:"))

    
    
    ----------------------
    앱 버전: \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "알 수 없음")
    iOS 버전: \(UIDevice.current.systemVersion)
    기기: \(UIDevice.current.model)
    ----------------------
    """

    let urlString = "mailto:\(email)?subject=\(subject)&body=\(body)"
      .addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""

    if let url = URL(string: urlString) {
      UIApplication.shared.open(url)
    }
  }
}

#Preview {
  Setting()
}
