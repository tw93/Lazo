import Foundation

public struct PhoneRect: Codable, Sendable, Equatable {
    public var x: Int
    public var y: Int
    public var w: Int
    public var h: Int

    public init(x: Int, y: Int, w: Int, h: Int) {
        self.x = x
        self.y = y
        self.w = w
        self.h = h
    }

    public func contains(x px: Int, y py: Int) -> Bool {
        px >= x && px <= (x + w) && py >= y && py <= (y + h)
    }

    public static func parse(_ raw: String) -> PhoneRect? {
        let parts = raw.split(separator: ",").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
        guard parts.count == 4, parts[2] > 0, parts[3] > 0 else { return nil }
        return PhoneRect(x: parts[0], y: parts[1], w: parts[2], h: parts[3])
    }
}

public enum PhoneRiskVerdict: Sendable, Equatable {
    case safe
    case blockedApp(String)
    case lockOrCredentialScreen(String)
    case riskyAction(category: String, matched: String)
}

/// Deterministic, pure-Swift safety, privacy, and compact-diff helpers for `lazo phone`.
/// Enforces hard local guardrails (finance/password hiding, OTP masking, lock-screen typing block,
/// and destructive/payment tap blocking) without any background daemon or third-party dependencies.
public enum PhoneSafetyGuard {
    private static let builtInBlockedBundlePrefixes: [String] = [
        "com.apple.Passwords",
        "com.apple.Passbook",
        "com.agilebits.onepassword",
        "com.bitwarden.",
        "com.lastpass.",
        "com.alipay.",
        "com.paypal.",
        "com.cmbchina.",
        "com.icbc.",
        "com.ccb.",
        "com.bankofchina.",
        "com.abchina.",
        "com.hsbc.",
        "com.chase.",
    ]

    private static let blockedAppNameKeywords: [String] = [
        "bank", "wallet", "passwords", "1password", "bitwarden", "keychain",
        "银行", "銀行", "钱包", "錢包", "密码", "密碼", "证券", "證券", "支付宝", "支付寶",
    ]

    private static let lockCredentialBundleIDs: Set<String> = [
        "com.apple.CoreAuthUI",
        "com.apple.SecurityAgent",
    ]

    private static let credentialPromptKeywords: [String] = [
        "enter passcode", "iphone passcode", "enter password", "apple id password",
        "输入密码", "锁屏密码", "触控 id", "面容 id", "パスコード", "비밀번호",
    ]

    private static let paymentKeywords: [String] = [
        "confirm payment", "pay now", "place order", "buy now", "transfer now", "send money",
        "确认支付", "立即支付", "确认付款", "立即付款", "确认转账", "立即转账", "提交订单", "付款", "转账",
        "支払う", "決済", "振込", "購入を確定",
    ]

    private static let destructiveKeywords: [String] = [
        "erase all", "erase iphone", "factory reset", "delete account", "permanently delete",
        "uninstall", "install now", "download and install", "update now",
        "抹掉所有", "抹掉", "永久删除", "注销账号", "删除账号", "立即安装", "下载并安装", "现在更新", "彻底删除",
        "すべてのコンテンツと設定を消去", "完全に削除", "今すぐインストール",
    ]

    private static let singleWordDestructiveOrMoney: Set<String> = [
        "pay", "erase", "delete", "uninstall", "reset",
        "支付", "付款", "转账", "抹掉", "删除", "卸载", "重置",
        "削除", "消去",
    ]

    private static let safeNounNegatives: [String] = [
        "order history", "payment methods", "payment method", "billing history", "deleted items", "recently deleted",
        "订单记录", "支付方式", "付款方式", "账单", "最近删除", "已删除",
        "注文履歴", "支払い方法", "最近削除した項目",
    ]

    private static let otpContextKeywords: [String] = [
        "verification code", "verify code", "security code", "passcode", "one-time", "otp", "2fa", "auth code",
        "验证码", "驗證碼", "校验码", "動態碼", "动态码", "安全码", "認證碼",
        "認証コード", "確認コード", "인증번호",
    ]

    // MARK: - App & Screen Checks

    public static func isBlockedApp(
        bundleID: String,
        appName: String,
        extraBlocked: [String] = []
    ) -> Bool {
        let lowerID = bundleID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let lowerName = appName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        for entry in extraBlocked {
            let trimmed = entry.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if trimmed.isEmpty { continue }
            if trimmed.hasSuffix("*") {
                let prefix = String(trimmed.dropLast())
                if lowerID.hasPrefix(prefix) { return true }
            } else if lowerID == trimmed || lowerName == trimmed {
                return true
            }
        }

        for prefix in builtInBlockedBundlePrefixes {
            if lowerID.hasPrefix(prefix.lowercased()) {
                return true
            }
        }

        if !lowerName.isEmpty {
            for kw in blockedAppNameKeywords where lowerName.contains(kw) {
                return true
            }
        }
        return false
    }

    public static func isLockOrCredentialScreen(_ state: PhoneScreenState) -> Bool {
        if state.locked || PhoneController.isLockScreen(state) {
            return true
        }
        if lockCredentialBundleIDs.contains(state.bundleID) {
            return true
        }
        let joined = state.elements.map(\.label).joined(separator: "\n").lowercased()
        for kw in credentialPromptKeywords where joined.contains(kw) {
            return true
        }
        return false
    }

    public static func evaluateTap(
        element: PhoneUIElement,
        in state: PhoneScreenState,
        privacyGuard: Bool = false,
        extraBlocked: [String] = []
    ) -> PhoneRiskVerdict {
        if privacyGuard && isBlockedApp(bundleID: state.bundleID, appName: state.appName, extraBlocked: extraBlocked) {
            return .blockedApp(state.bundleID.isEmpty ? state.appName : state.bundleID)
        }
        if isLockOrCredentialScreen(state) && state.bundleID != "com.apple.springboard" {
            return .lockOrCredentialScreen("credential/passcode prompt active")
        }

        let raw = element.label.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = raw.lowercased()
        guard !lower.isEmpty else { return .safe }

        for safeNoun in safeNounNegatives where lower.contains(safeNoun) {
            return .safe
        }

        for kw in paymentKeywords where lower.contains(kw) {
            return .riskyAction(category: "payment", matched: raw)
        }
        for kw in destructiveKeywords where lower.contains(kw) {
            return .riskyAction(category: "destructive", matched: raw)
        }
        if singleWordDestructiveOrMoney.contains(lower) {
            let category = (lower == "pay" || lower == "支付" || lower == "付款" || lower == "转账") ? "payment" : "destructive"
            return .riskyAction(category: category, matched: raw)
        }
        return .safe
    }

    public static func evaluateType(
        in state: PhoneScreenState,
        privacyGuard: Bool = false,
        extraBlocked: [String] = []
    ) -> PhoneRiskVerdict {
        if privacyGuard && isBlockedApp(bundleID: state.bundleID, appName: state.appName, extraBlocked: extraBlocked) {
            return .blockedApp(state.bundleID.isEmpty ? state.appName : state.bundleID)
        }
        if isLockOrCredentialScreen(state) {
            return .lockOrCredentialScreen("refusing to type on lock/passcode/credential screen")
        }
        return .safe
    }

    // MARK: - OTP Masking

    /// Masks 4-8 digit verification codes (or 3+3 / 4+4 split codes) when OTP context is present on the line.
    /// Leaves coordinate brackets `{x y w h}` and non-OTP text untouched.
    public static func maskOTPCodes(in text: String) -> String {
        guard let codeRegex = try? NSRegularExpression(pattern: #"(?<![0-9.])(\d{4,8}|\d{3}[-\s]\d{3}|\d{4}[-\s]\d{4})(?![0-9.])"#) else {
            return text
        }
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var out: [String] = []
        out.reserveCapacity(lines.count)
        for line in lines {
            let lower = line.lowercased()
            let hasOTPContext = otpContextKeywords.contains { lower.contains($0) }
            guard hasOTPContext else {
                out.append(line)
                continue
            }
            // Only mask before any `{x y w h}` bounds suffix so geometry stays intact.
            let boundsRange = line.range(of: " {")
            let head = boundsRange.map { String(line[..<$0.lowerBound]) } ?? line
            let tail = boundsRange.map { String(line[$0.lowerBound...]) } ?? ""
            let nsHead = head as NSString
            let maskedHead = codeRegex.stringByReplacingMatches(
                in: head,
                range: NSRange(location: 0, length: nsHead.length),
                withTemplate: "[REDACTED-OTP]"
            )
            out.append(maskedHead + tail)
        }
        return out.joined(separator: "\n")
    }

    // MARK: - Compact Semantic Screen Diff

    private struct ElementKey: Hashable {
        let kind: String
        let label: String
        let occurrence: Int
    }

    public static func formatDiff(previous: PhoneScreenState?, current: PhoneScreenState) -> String {
        let header = "\(current.appName.isEmpty ? "Unknown" : current.appName) (\(current.bundleID.isEmpty ? "unknown" : current.bundleID)), \(current.width)x\(current.height), locked \(current.locked), \(current.elements.count) elements"

        guard let prev = previous,
              !prev.bundleID.isEmpty,
              prev.bundleID == current.bundleID else {
            var lines = [header + " [full]"]
            for el in current.elements {
                let c = el.center
                lines.append("  \(el.kind) \"\(el.label)\" @\(c.x),\(c.y)")
            }
            return lines.joined(separator: "\n")
        }

        func keyed(_ elements: [PhoneUIElement]) -> ([ElementKey], [ElementKey: PhoneUIElement]) {
            var counts: [String: Int] = [:]
            var order: [ElementKey] = []
            var map: [ElementKey: PhoneUIElement] = [:]
            for el in elements {
                let sig = "\(el.kind)\u{0}\(el.label)"
                let occ = counts[sig, default: 0]
                counts[sig] = occ + 1
                let k = ElementKey(kind: el.kind, label: el.label, occurrence: occ)
                order.append(k)
                map[k] = el
            }
            return (order, map)
        }

        let (prevOrder, prevMap) = keyed(prev.elements)
        let (curOrder, curMap) = keyed(current.elements)

        var added: [String] = []
        var removed: [String] = []
        var moved: [String] = []

        for k in curOrder {
            guard let el = curMap[k] else { continue }
            let c = el.center
            if let old = prevMap[k] {
                let oc = old.center
                if abs(c.x - oc.x) > 8 || abs(c.y - oc.y) > 8 {
                    moved.append("~ \(el.kind) \"\(el.label)\" @\(c.x),\(c.y) (was @\(oc.x),\(oc.y))")
                }
            } else {
                added.append("+ \(el.kind) \"\(el.label)\" @\(c.x),\(c.y)")
            }
        }
        for k in prevOrder where curMap[k] == nil {
            if let old = prevMap[k] {
                removed.append("- \(old.kind) \"\(old.label)\"")
            }
        }

        if added.isEmpty && removed.isEmpty && moved.isEmpty {
            return header + " [unchanged]"
        }
        var lines = [header + " [diff: +\(added.count) -\(removed.count) ~\(moved.count)]"]
        lines.append(contentsOf: added)
        lines.append(contentsOf: removed)
        lines.append(contentsOf: moved)
        return lines.joined(separator: "\n")
    }
}
