// 更新包是不是同一个人签的：校验值和安装包放在同一个 Release 里，能换掉包的人也能换掉校验值，所以还要核对签名证书。
// 新包要满足正在运行的这个 App 的签名要求（Bundle ID 和证书都相同）。换证书以后，旧版本会拒绝自动更新，用户要手动下载一次。

import Foundation
import Security

nonisolated enum UpdateSigner {
  /// 正在运行的 App 的签名要求；nil = 没有证书（自己从源码构建、ad-hoc 签名的），没有东西可以核对
  static func ownRequirement() throws -> SecRequirement? {
    var me: SecCode?
    guard SecCodeCopySelf([], &me) == errSecSuccess, let me else { throw failure }
    var code: SecStaticCode?
    guard SecCodeCopyStaticCode(me, [], &code) == errSecSuccess, let code else { throw failure }
    return try requirement(of: code)
  }

  static func requirement(of url: URL) throws -> SecRequirement? { try requirement(of: staticCode(url)) }

  /// 不满足就抛出，不能安装
  static func check(_ app: URL, _ requirement: SecRequirement?) throws {
    guard let requirement else { return }
    let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSCheckNestedCode | kSecCSStrictValidate)
    guard SecStaticCodeCheckValidity(try staticCode(app), flags, requirement) == errSecSuccess else {
      throw UpdaterError.install("新版本的签名者和现在的版本不同，没有安装。请到 GitHub 的发布页核对后手动下载")
    }
  }

  private static var failure: UpdaterError { .install("读不到签名信息，没有安装") }

  private static func staticCode(_ url: URL) throws -> SecStaticCode {
    var code: SecStaticCode?
    guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code else { throw failure }
    return code
  }

  private static func requirement(of code: SecStaticCode) throws -> SecRequirement? {
    var info: CFDictionary?
    guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess else { throw failure }
    let certificates = (info as? [String: Any])?[kSecCodeInfoCertificates as String] as? [SecCertificate] ?? []
    guard !certificates.isEmpty else { return nil }
    var r: SecRequirement?
    guard SecCodeCopyDesignatedRequirement(code, [], &r) == errSecSuccess, let r else { throw failure }
    return r
  }
}
