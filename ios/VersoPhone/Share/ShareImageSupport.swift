// 让 Mac 版的分享图视图（Sources/VersoApp/Views/Share/ShareImageViews.swift，project.yml 直接引用同一份）能在 iOS 上编译：
// 那份文件只用到 NSFont 和 NoteType 的两个函数，这里给出 iOS 的对应实现。
import SwiftUI
import UIKit

typealias NSFont = UIFont

/// 同 Mac 的 NoteType：拉丁字母用 Charter。中文与 Mac 不同：iOS 不带宋体，由系统落到苹方
enum NoteType {
  private static var cache: [String: UIFont] = [:]

  private static func uiSerif(_ size: CGFloat, _ weight: UIFont.Weight) -> UIFont {
    let key = "\(size)-\(weight.rawValue)"
    if let f = cache[key] { return f }
    let bold = weight.rawValue >= UIFont.Weight.semibold.rawValue
    let font = UIFont(name: bold ? "Charter-Bold" : "Charter-Roman", size: size) ?? .systemFont(ofSize: size, weight: weight)
    cache[key] = font
    return font
  }

  static func serif(_ size: CGFloat, _ weight: UIFont.Weight = .regular) -> Font { Font(uiSerif(size, weight)) }

  static func lineSpacing(_ size: CGFloat, _ multiple: CGFloat, _ weight: UIFont.Weight = .regular) -> CGFloat {
    let f = uiSerif(size, weight)
    return max(0, (size * multiple - ceil(f.ascender - f.descender + f.leading)).rounded())
  }
}
