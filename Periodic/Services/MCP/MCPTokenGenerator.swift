import Foundation
import Security

enum MCPTokenGenerator {
    enum TokenError: LocalizedError {
        case randomGenerationFailed(OSStatus)

        var errorDescription: String? {
            switch self {
            case .randomGenerationFailed(let status):
                "无法生成 MCP 访问令牌（\(status)）。"
            }
        }
    }

    static func generate() throws -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        guard status == errSecSuccess else {
            throw TokenError.randomGenerationFailed(status)
        }
        return Data(bytes)
            .base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}
