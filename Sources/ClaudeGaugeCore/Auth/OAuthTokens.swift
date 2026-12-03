import Foundation

public struct OAuthTokens: Codable, Equatable, Sendable {
  public let accessToken: String
  public let refreshToken: String?
  public let expiresAt: Date?
  public let subscriptionType: String?
  public let scopes: [String]?
  public let organizationId: String?
  public let organizationName: String?
  public let accountId: String?
  public let accountEmail: String?

  public init(
    accessToken: String, refreshToken: String?, expiresAt: Date?, subscriptionType: String?,
    scopes: [String]?, organizationId: String? = nil, organizationName: String? = nil,
    accountId: String? = nil, accountEmail: String? = nil
  ) {
    self.accessToken = accessToken
    self.refreshToken = refreshToken
    self.expiresAt = expiresAt
    self.subscriptionType = subscriptionType
    self.scopes = scopes
    self.organizationId = organizationId
    self.organizationName = organizationName
    self.accountId = accountId
    self.accountEmail = accountEmail
  }

  // Duas contas da mesma org são usuários diferentes: o que identifica é o
  // account uuid. Só cai pro org id quando nenhum dos dois tokens tem account
  // uuid (formato antigo), pra não fundir um token legado com um usuário novo.
  public func identifiesSameAccount(as other: OAuthTokens) -> Bool {
    if let accountId, let otherAccountId = other.accountId { return accountId == otherAccountId }
    if accountId != nil || other.accountId != nil { return false }
    guard let organizationId else { return false }
    return organizationId == other.organizationId
  }

  public var isExpired: Bool {
    guard let expiresAt else { return false }
    return Date() >= expiresAt.addingTimeInterval(-300)
  }
}
