// V8（Node）的 Date.parse / toISOString / toUTCString 移植。
// TS 版的 publishedAt 是 Date.parse 的结果，没有 guid 和链接的条目还用 new Date(x).toISOString() 参与兜底 guid，
// 所以日期解析必须和 V8 逐毫秒一致。照 V8 src/date/dateparser{.h,-inl.h,.cc} 移植：
// 先按 ES5 ISO 格式解析，剩下的交给旧式（legacy）解析器；没有时区的按本地时间（date-only 的 ISO 格式按 UTC）。

public import Foundation

public enum JSDate {
  public static func parse(_ s: String, timeZone: TimeZone = .current) -> Int64? {
    guard let out = DateParser.parse(Array(s.unicodeScalars)) else { return nil }
    let day = makeDay(Double(out.year), Double(out.month), Double(out.day))
    let time = Double(out.hour) * 3_600_000 + Double(out.minute) * 60_000 + Double(out.second) * 1000 + Double(out.ms)
    var date = day * 86_400_000 + time
    let maxTime = 8.64e15
    if let offset = out.utcOffsetSeconds {
      date -= Double(offset) * 1000
      if abs(date) > maxTime { return nil }
    } else {
      if abs(date) > maxTime + 864e5 { return nil }
      date = localToUTC(date, timeZone)
    }
    guard abs(date) <= maxTime else { return nil }
    return Int64(date.rounded(.towardZero))
  }

  /// new Date(ms).toISOString()；超出范围返回 nil（JS 抛 RangeError）
  public static func isoString(_ ms: Int64) -> String? {
    guard abs(Double(ms)) <= 8.64e15 else { return nil }
    let (y, mo, d, h, mi, s, milli) = components(ms)
    let year = (0...9999).contains(y) ? pad(y, 4) : (y < 0 ? "-" : "+") + pad(abs(y), 6)
    return "\(year)-\(pad(mo, 2))-\(pad(d, 2))T\(pad(h, 2)):\(pad(mi, 2)):\(pad(s, 2)).\(pad(milli, 3))Z"
  }

  /// new Date(ms).toUTCString()，如 "Mon, 24 Nov 2025 16:00:00 GMT"
  public static func utcString(_ ms: Int64) -> String {
    let (y, mo, d, h, mi, s, _) = components(ms)
    let days = floorDiv(ms, 86_400_000)
    let weekday = Int((days % 7 + 11) % 7)  // 1970-01-01 是星期四
    let year = y < 0 ? "-" + pad(-y, 6) : pad(y, 4)
    return "\(weekdays[weekday]), \(pad(d, 2)) \(months[mo - 1]) \(year) \(pad(h, 2)):\(pad(mi, 2)):\(pad(s, 2)) GMT"
  }

  static let weekdays = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"]
  static let months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]

  static func pad(_ n: Int, _ width: Int) -> String {
    let s = String(n)
    return s.count >= width ? s : String(repeating: "0", count: width - s.count) + s
  }

  static func floorDiv(_ a: Int64, _ b: Int64) -> Int64 { a >= 0 ? a / b : -((-a + b - 1) / b) }

  /// 年、月（1–12）、日、时、分、秒、毫秒（UTC）
  static func components(_ ms: Int64) -> (Int, Int, Int, Int, Int, Int, Int) {
    let days = floorDiv(ms, 86_400_000)
    let rem = ms - days * 86_400_000
    let (y, m, d) = civilFromDays(days)
    return (y, m, d, Int(rem / 3_600_000), Int(rem / 60_000 % 60), Int(rem / 1000 % 60), Int(rem % 1000))
  }

  // Howard Hinnant 的 days_from_civil / civil_from_days（前推格里历）
  static func daysFromCivil(_ y0: Int64, _ m: Int64, _ d: Int64) -> Int64 {
    let y = m <= 2 ? y0 - 1 : y0
    let era = (y >= 0 ? y : y - 399) / 400
    let yoe = y - era * 400
    let doy = (153 * (m + (m > 2 ? -3 : 9)) + 2) / 5 + d - 1
    let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
    return era * 146_097 + doe - 719_468
  }

  static func civilFromDays(_ z0: Int64) -> (Int, Int, Int) {
    let z = z0 + 719_468
    let era = (z >= 0 ? z : z - 146_096) / 146_097
    let doe = z - era * 146_097
    let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146_096) / 365
    let y = yoe + era * 400
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
    let mp = (5 * doy + 2) / 153
    let d = doy - (153 * mp + 2) / 5 + 1
    let m = mp < 10 ? mp + 3 : mp - 9
    return (Int(m <= 2 ? y + 1 : y), Int(m), Int(d))
  }

  /// ES MakeDay（month 从 0 开始，可以越界；日期越界按天数顺延，如 2 月 31 日 → 3 月 3 日）
  static func makeDay(_ year: Double, _ month: Double, _ date: Double) -> Double {
    let ym = year + (month / 12).rounded(.down)
    let mn = month.truncatingRemainder(dividingBy: 12)
    let m = mn < 0 ? mn + 12 : mn
    return Double(daysFromCivil(Int64(ym), Int64(m) + 1, 1)) + date - 1
  }

  /// V8 DateCache::ToUTC：按本地时间的时区偏移换算（夏令时由 TimeZone 处理）
  static func localToUTC(_ local: Double, _ tz: TimeZone) -> Double {
    let guess = local - Double(tz.secondsFromGMT(for: Date(timeIntervalSince1970: local / 1000))) * 1000
    return local - Double(tz.secondsFromGMT(for: Date(timeIntervalSince1970: guess / 1000))) * 1000
  }
}

// MARK: - V8 DateParser

enum DateParser {
  static let none = Int.max

  struct Output {
    var year = 0, month = 0, day = 0, hour = 0, minute = 0, second = 0, ms = 0
    var utcOffsetSeconds: Int?
  }

  enum KeywordType { case invalid, monthName, timeZoneName, timeSeparator, amPm }

  enum Token: Equatable {
    case invalid
    case end
    case number(Int, length: Int)
    case symbol(Unicode.Scalar)
    case whiteSpace
    case keyword(KeywordType, value: Int, length: Int)
    case unknown

    var isNumber: Bool { if case .number = self { true } else { false } }
    var number: Int { if case .number(let n, _) = self { n } else { 0 } }
    func isFixedLengthNumber(_ k: Int) -> Bool { if case .number(_, let l) = self { l == k } else { false } }
    func isSymbol(_ c: Unicode.Scalar) -> Bool { self == .symbol(c) }
    var isAsciiSign: Bool { isSymbol("+") || isSymbol("-") }
    var asciiSign: Int { isSymbol("-") ? -1 : 1 }
    var isKeywordZ: Bool { if case .keyword(.timeZoneName, 0, 1) = self { true } else { false } }
    func isKeywordType(_ t: KeywordType) -> Bool { if case .keyword(let k, _, _) = self { k == t } else { false } }
  }

  static let keywords: [(String, KeywordType, Int)] = [
    ("jan", .monthName, 1), ("feb", .monthName, 2), ("mar", .monthName, 3), ("apr", .monthName, 4), ("may", .monthName, 5),
    ("jun", .monthName, 6), ("jul", .monthName, 7), ("aug", .monthName, 8), ("sep", .monthName, 9), ("oct", .monthName, 10),
    ("nov", .monthName, 11), ("dec", .monthName, 12), ("am", .amPm, 0), ("pm", .amPm, 12), ("ut", .timeZoneName, 0),
    ("utc", .timeZoneName, 0), ("z", .timeZoneName, 0), ("gmt", .timeZoneName, 0), ("cdt", .timeZoneName, -5),
    ("cst", .timeZoneName, -6), ("edt", .timeZoneName, -4), ("est", .timeZoneName, -5), ("mdt", .timeZoneName, -6),
    ("mst", .timeZoneName, -7), ("pdt", .timeZoneName, -7), ("pst", .timeZoneName, -8), ("t", .timeSeparator, 0),
  ]

  /// KeywordTable::Lookup：前 3 个字符匹配；比关键字长的词只允许是月份名
  static func lookup(_ prefix: String, _ length: Int) -> (KeywordType, Int) {
    for (k, t, v) in keywords where k == prefix {
      if length <= 3 || t == .monthName { return (t, v) }
    }
    return (.invalid, 0)
  }

  static func isWhiteSpace(_ c: Unicode.Scalar) -> Bool {
    switch c.value {
    case 0x09, 0x0A, 0x0B, 0x0C, 0x0D, 0x20, 0xA0, 0x1680, 0x2000...0x200A, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000, 0xFEFF: true
    default: false
    }
  }

  /// DateStringTokenizer：一次向前看一个记号
  struct Scanner {
    let s: [Unicode.Scalar]
    var pos = 0
    var nextToken: Token = .end

    init(_ s: [Unicode.Scalar]) {
      self.s = s
      nextToken = scan()
    }

    var ch: Unicode.Scalar? { pos < s.count ? s[pos] : nil }
    func isDigit(_ c: Unicode.Scalar?) -> Bool { c.map { (0x30...0x39).contains($0.value) } ?? false }

    mutating func scan() -> Token {
      let pre = pos
      guard let c = ch else { return .end }
      if isDigit(c) {
        // ReadUnsignedNumeral：跳过前导 0，最多取 9 位有效数字
        while ch == "0" { pos += 1 }
        var n = 0, i = 0
        while isDigit(ch) {
          if i < 9 { n = n * 10 + Int(ch!.value - 0x30) }
          i += 1
          pos += 1
        }
        return .number(n, length: pos - pre)
      }
      if [":", "-", "+", ".", ")"].contains(c) {
        pos += 1
        return .symbol(c)
      }
      if c.value >= 0x41, !DateParser.isWhiteSpace(c) {
        var prefix = ""
        var length = 0
        while let w = ch, w.value >= 0x41, !DateParser.isWhiteSpace(w) {
          if length < 3 {
            prefix.unicodeScalars.append((0x41...0x5A).contains(w.value) ? Unicode.Scalar(w.value | 0x20)! : w)
          }
          length += 1
          pos += 1
        }
        let (t, v) = DateParser.lookup(prefix, length)
        return .keyword(t, value: v, length: length)
      }
      if DateParser.isWhiteSpace(c) {
        pos += 1
        return .whiteSpace
      }
      if c == "(" {
        var balance = 0
        repeat {
          if ch == ")" { balance -= 1 } else if ch == "(" { balance += 1 }
          pos += 1
        } while balance > 0 && ch != nil
        return .unknown
      }
      pos += 1
      return .unknown
    }

    mutating func next() -> Token {
      let r = nextToken
      nextToken = scan()
      return r
    }
    func peek() -> Token { nextToken }
    mutating func skipSymbol(_ c: Unicode.Scalar) -> Bool {
      guard nextToken.isSymbol(c) else { return false }
      _ = next()
      return true
    }
  }

  struct DayComposer {
    var comp: [Int] = []
    var namedMonth = DateParser.none
    var isISODate = false
    var isEmpty: Bool { comp.isEmpty }
    mutating func add(_ n: Int) -> Bool {
      guard comp.count < 3 else { return false }
      comp.append(n)
      return true
    }
    static func isMonth(_ x: Int) -> Bool { (1...12).contains(x) }
    static func isDay(_ x: Int) -> Bool { (1...31).contains(x) }

    func write(_ out: inout Output) -> Bool {
      guard !comp.isEmpty else { return false }
      var c = comp
      while c.count < 3 { c.append(1) }
      var year = 0, month = DateParser.none, day = DateParser.none
      if namedMonth == DateParser.none {
        if isISODate || !Self.isDay(c[0]) {
          year = c[0]
          month = c[1]
          day = c[2]
        } else {
          month = c[0]
          day = c[1]
          year = c[2]
        }
      } else {
        month = namedMonth
        if !Self.isDay(c[0]) {
          year = c[0]
          day = c[1]
        } else {
          day = c[0]
          year = c[1]
        }
      }
      if !isISODate {
        if (0...49).contains(year) { year += 2000 } else if (50...99).contains(year) { year += 1900 }
      }
      guard Self.isMonth(month), Self.isDay(day) else { return false }
      out.year = year
      out.month = month - 1
      out.day = day
      return true
    }
  }

  struct TimeComposer {
    var comp: [Int] = []
    var hourOffset = DateParser.none
    var isEmpty: Bool { comp.isEmpty }
    static func isHour(_ x: Int) -> Bool { (0...23).contains(x) }
    static func isMinute(_ x: Int) -> Bool { (0...59).contains(x) }
    static func isSecond(_ x: Int) -> Bool { (0...59).contains(x) }
    static func isHour12(_ x: Int) -> Bool { (0...12).contains(x) }
    static func isMillisecond(_ x: Int) -> Bool { (0...999).contains(x) }

    func isExpecting(_ n: Int) -> Bool {
      (comp.count == 1 && Self.isMinute(n)) || (comp.count == 2 && Self.isSecond(n)) || (comp.count == 3 && Self.isMillisecond(n))
    }
    mutating func add(_ n: Int) -> Bool {
      guard comp.count < 4 else { return false }
      comp.append(n)
      return true
    }
    mutating func addFinal(_ n: Int) -> Bool {
      guard add(n) else { return false }
      while comp.count < 4 { comp.append(0) }
      return true
    }

    func write(_ out: inout Output) -> Bool {
      var c = comp
      while c.count < 4 { c.append(0) }
      var hour = c[0]
      let minute = c[1], second = c[2], ms = c[3]
      if hourOffset != DateParser.none {
        guard Self.isHour12(hour) else { return false }
        hour = hour % 12 + hourOffset
      }
      if !Self.isHour(hour) || !Self.isMinute(minute) || !Self.isSecond(second) || !Self.isMillisecond(ms) {
        guard hour == 24, minute == 0, second == 0, ms == 0 else { return false }
      }
      out.hour = hour
      out.minute = minute
      out.second = second
      out.ms = ms
      return true
    }
  }

  struct TimeZoneComposer {
    var sign = DateParser.none, hour = DateParser.none, minute = DateParser.none
    mutating func set(_ offsetHours: Int) {
      sign = offsetHours < 0 ? -1 : 1
      hour = abs(offsetHours)
      minute = 0
    }
    mutating func setSign(_ s: Int) { sign = s < 0 ? -1 : 1 }
    func isExpecting(_ n: Int) -> Bool { hour != DateParser.none && minute == DateParser.none && TimeComposer.isMinute(n) }
    var isUTC: Bool { hour == 0 && minute == 0 }
    var isEmpty: Bool { hour == DateParser.none }

    func write(_ out: inout Output) -> Bool {
      guard sign != DateParser.none else {
        out.utcOffsetSeconds = nil
        return true
      }
      let h = hour == DateParser.none ? 0 : hour
      let m = minute == DateParser.none ? 0 : minute
      let total = h * 3600 + m * 60
      guard total <= 0x3FFF_FFFF else { return false }  // Smi::kMaxValue
      out.utcOffsetSeconds = sign < 0 ? -total : total
      return true
    }
  }

  /// 毫秒：取原数字的前三位有效数字（按位数推断前导 0）
  static func readMilliseconds(_ t: Token) -> Int {
    guard case .number(var n, var length) = t else { return 0 }
    if length == 1 {
      n *= 100
    } else if length == 2 {
      n *= 10
    } else if length > 3 {
      if length > 9 { length = 9 }
      var factor = 1
      repeat {
        factor *= 10
        length -= 1
      } while length > 3
      n /= factor
    }
    return n
  }

  static func parseES5(_ sc: inout Scanner, _ day: inout DayComposer, _ time: inout TimeComposer, _ tz: inout TimeZoneComposer) -> Token {
    if sc.peek().isAsciiSign {
      let signToken = sc.next()
      guard sc.peek().isFixedLengthNumber(6) else { return signToken }
      let sign = signToken.asciiSign
      let year = sc.next().number
      if sign < 0, year == 0 { return signToken }
      _ = day.add(sign * year)
    } else if sc.peek().isFixedLengthNumber(4) {
      _ = day.add(sc.next().number)
    } else {
      return sc.next()
    }
    if sc.skipSymbol("-") {
      guard sc.peek().isFixedLengthNumber(2), DayComposer.isMonth(sc.peek().number) else { return sc.next() }
      _ = day.add(sc.next().number)
      if sc.skipSymbol("-") {
        guard sc.peek().isFixedLengthNumber(2), DayComposer.isDay(sc.peek().number) else { return sc.next() }
        _ = day.add(sc.next().number)
      }
    }
    if !sc.peek().isKeywordType(.timeSeparator) {
      if sc.peek() != .end { return sc.next() }
    } else {
      _ = sc.next()
      guard sc.peek().isFixedLengthNumber(2), (0...24).contains(sc.peek().number) else { return .invalid }
      let hourIs24 = sc.peek().number == 24
      _ = time.add(sc.next().number)
      guard sc.skipSymbol(":") else { return .invalid }
      guard sc.peek().isFixedLengthNumber(2), TimeComposer.isMinute(sc.peek().number), !(hourIs24 && sc.peek().number > 0) else {
        return .invalid
      }
      _ = time.add(sc.next().number)
      if sc.skipSymbol(":") {
        guard sc.peek().isFixedLengthNumber(2), TimeComposer.isSecond(sc.peek().number), !(hourIs24 && sc.peek().number > 0) else {
          return .invalid
        }
        _ = time.add(sc.next().number)
        if sc.skipSymbol(".") {
          guard sc.peek().isNumber, !(hourIs24 && sc.peek().number > 0) else { return .invalid }
          _ = time.add(readMilliseconds(sc.next()))
        }
      }
      if sc.peek().isKeywordZ {
        _ = sc.next()
        tz.set(0)
      } else if sc.peek().isSymbol("+") || sc.peek().isSymbol("-") {
        tz.setSign(sc.next().isSymbol("+") ? 1 : -1)
        if sc.peek().isFixedLengthNumber(4) {
          let hm = sc.next().number
          let h = hm / 100, m = hm % 100
          guard TimeComposer.isHour(h), TimeComposer.isMinute(m) else { return .invalid }
          tz.hour = h
          tz.minute = m
        } else {
          guard sc.peek().isFixedLengthNumber(2), TimeComposer.isHour(sc.peek().number) else { return .invalid }
          tz.hour = sc.next().number
          guard sc.skipSymbol(":") else { return .invalid }
          guard sc.peek().isFixedLengthNumber(2), TimeComposer.isMinute(sc.peek().number) else { return .invalid }
          tz.minute = sc.next().number
        }
      }
      if sc.peek() != .end { return .invalid }
    }
    // 没有时区时：只有日期按 UTC，带时间按本地时间
    if tz.isEmpty, time.isEmpty { tz.set(0) }
    day.isISODate = true
    return .end
  }

  static func parse(_ s: [Unicode.Scalar]) -> Output? {
    var sc = Scanner(s)
    var tz = TimeZoneComposer()
    var time = TimeComposer()
    var day = DayComposer()
    var token = parseES5(&sc, &day, &time, &tz)
    if token == .invalid { return nil }
    var hasReadNumber = !day.isEmpty

    while token != .end {
      switch token {
      case .number(let n, _):
        hasReadNumber = true
        if sc.skipSymbol(":") {
          if sc.skipSymbol(":") {
            guard time.isEmpty else { return nil }
            _ = time.add(n)
            _ = time.add(0)
          } else {
            guard time.add(n) else { return nil }
            if sc.peek().isSymbol(".") { _ = sc.next() }
          }
        } else if sc.skipSymbol("."), time.isExpecting(n) {
          _ = time.add(n)
          guard sc.peek().isNumber else { return nil }
          let ms = readMilliseconds(sc.next())
          guard ms >= 0, time.addFinal(ms) else { return nil }
        } else if tz.isExpecting(n) {
          tz.minute = n
        } else if time.isExpecting(n) {
          _ = time.addFinal(n)
          let p = sc.peek()
          if p != .end, p != .whiteSpace, !p.isKeywordZ, !p.isAsciiSign { return nil }
        } else {
          guard day.add(n) else { return nil }
          _ = sc.skipSymbol("-")
        }
      case .keyword(let type, let value, _):
        if type == .amPm, !time.isEmpty {
          time.hourOffset = value
        } else if type == .monthName {
          day.namedMonth = value
          _ = sc.skipSymbol("-")
        } else if type == .timeZoneName, hasReadNumber {
          tz.set(value)
        } else {
          // 读到数字之后不能再有无法识别的词；数字前的词必须和数字之间有分隔
          if hasReadNumber { return nil }
          if sc.peek().isNumber { return nil }
        }
      case .symbol where token.isAsciiSign && (tz.isUTC || !time.isEmpty):
        tz.setSign(token.asciiSign)
        var n = 0, length = 0
        if case .number(let v, let l) = sc.peek() {
          _ = sc.next()
          n = v
          length = l
        }
        hasReadNumber = true
        if sc.peek().isSymbol(":") {
          tz.hour = n
          tz.minute = DateParser.none
        } else if length == 1 || length == 2 {
          tz.hour = n
          tz.minute = 0
        } else if length == 3 || length == 4 {
          tz.hour = n / 100
          tz.minute = n % 100
        } else {
          return nil
        }
      case .symbol where (token.isAsciiSign || token.isSymbol(")")) && hasReadNumber:
        return nil
      default:
        break
      }
      token = sc.next()
    }

    var out = Output()
    guard day.write(&out), time.write(&out), tz.write(&out) else { return nil }
    return out
  }
}
