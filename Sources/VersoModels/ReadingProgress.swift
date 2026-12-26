/// 一篇文章读到哪了。恢复时先找段落，找不到再按百分比
public struct ReadingProgress: Hashable, Sendable {
  /// 0...100
  public var percent: Double
  /// 屏幕顶部那一段的内容 hash。不能存「b12」这种段落 id：编号按位置排，正文换过就指到别的段了
  public var blockHash: String?
  /// 在这一段里的位置，0...1（占段落高度的比例，换字号后仍然对得上）
  public var blockOffset: Double
  public init(percent: Double, blockHash: String? = nil, blockOffset: Double = 0) {
    self.percent = percent
    self.blockHash = blockHash
    self.blockOffset = blockOffset
  }

  /// 列表里「读到 40%」的数字；只有停在 10%–85% 才有
  public var shownPercent: Int? { (10...85).contains(percent) ? Int(percent.rounded()) : nil }
}
