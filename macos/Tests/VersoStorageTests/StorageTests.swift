import Testing
import VersoModels
@testable import VersoStorage

@Suite("密钥与游标")
struct StorageTests {
  @Test("内存密钥存储：空值报 VALIDATION，读写删")
  func memoryStore() throws {
    let s = InMemorySecretStore()
    #expect(throws: VersoError(.validation, "API Key 不能为空。")) { try s.write("  \n") }
    try s.write(" sk-abc \n")
    #expect(try s.read() == "sk-abc")
    try s.delete()
    #expect(try s.read() == nil)
  }

  @Test("掩码格式")
  func mask() {
    #expect(maskApiKey("sk-1234567890abcdef8f2a") == "sk-••••••••8f2a")
    #expect(maskApiKey("abcdefghijkl") == "••••••••ijkl")
    #expect(maskApiKey("short") == "••••••••")
  }

  @Test("游标与 TS 版相同：无填充 base64url 的 {\"p\":…,\"i\":…}")
  func cursor() throws {
    // node -e "console.log(Buffer.from(JSON.stringify({p:1733400000000,i:42})).toString('base64url'))"
    #expect(Cursor.encode(publishedAt: 1_733_400_000_000, id: 42) == "eyJwIjoxNzMzNDAwMDAwMDAwLCJpIjo0Mn0")
    let c = try Cursor.decode("eyJwIjoxNzMzNDAwMDAwMDAwLCJpIjo0Mn0")
    #expect(c.p == 1_733_400_000_000 && c.i == 42)
    #expect(throws: VersoError(.validation, "分页游标无效。")) { try Cursor.decode("!!") }
  }
}
