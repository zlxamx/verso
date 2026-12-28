// 更新包校验：拿不到校验值时必须拒绝，不能当作通过。
import CryptoKit
import Foundation
import Testing
import VersoModels
@testable import VersoApp

struct UpdateVerifyTests {
  private func release(sha256: String?, checksumURL: URL?) -> AppReleaseInfo {
    let u = URL(string: "https://example.com/Verso-arm64.zip")!
    return AppReleaseInfo(
      version: SemVer("99.0.0")!, tagName: "v99.0.0", title: "", notes: "", publishedAt: nil, htmlURL: u,
      asset: AppReleaseAsset(name: "Verso-arm64.zip", kind: .zip, downloadURL: u, size: 0, sha256: sha256), checksumAssetURL: checksumURL)
  }

  @Test("校验值一致才通过；不一致、校验文件下载失败、根本没有校验值都拒绝")
  func rejectsUnverifiable() throws {
    let file = FileManager.default.temporaryDirectory.appending(path: "verso-verify-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: file) }
    let data = Data("package".utf8)
    try data.write(to: file)
    let good = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()

    try UpdateCache.verify(file, release: release(sha256: good, checksumURL: nil))
    #expect(throws: UpdaterError.self) { try UpdateCache.verify(file, release: release(sha256: String(repeating: "0", count: 64), checksumURL: nil)) }
    // 端口 1 没有服务，立即连接失败
    #expect(throws: UpdaterError.self) { try UpdateCache.verify(file, release: release(sha256: nil, checksumURL: URL(string: "http://127.0.0.1:1/SHA256SUMS.txt"))) }
    #expect(throws: UpdaterError.self) { try UpdateCache.verify(file, release: release(sha256: nil, checksumURL: nil)) }
  }

  @Test("签名者相同才能装；改过签名的、没有证书的不行。自己没有证书时不核对")
  func rejectsOtherSigner() throws {
    // 系统程序有苹果的证书；复制一份换成 ad-hoc 签名，名字照抄
    let ls = URL(filePath: "/bin/ls")
    let fake = FileManager.default.temporaryDirectory.appending(path: "verso-signer-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: fake) }
    try FileManager.default.copyItem(at: ls, to: fake)
    let p = try Process.run(URL(filePath: "/usr/bin/codesign"), arguments: ["--force", "--sign", "-", "--identifier", "com.apple.ls", fake.path])
    p.waitUntilExit()
    #expect(p.terminationStatus == 0)

    let apple = try #require(try UpdateSigner.requirement(of: ls))
    try UpdateSigner.check(ls, apple)
    #expect(throws: UpdaterError.self) { try UpdateSigner.check(fake, apple) }
    #expect(throws: UpdaterError.self) { try UpdateSigner.check(URL(filePath: "/bin/cat"), apple) }
    #expect(try UpdateSigner.requirement(of: fake) == nil)
    try UpdateSigner.check(fake, nil)
  }
}
