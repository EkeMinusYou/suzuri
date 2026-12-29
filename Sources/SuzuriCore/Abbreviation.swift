import Foundation

public struct AbbreviationQuery: Sendable {
  public enum Operation: Sendable {
    case convert, complete, reverse, alternatives
    case contains(String)
    case unregister(String)
    case register(String)
  }
  public let key: String
  public let app: String
  public let session: UUID
  public let operation: Operation
}

public typealias AbbreviationLookup = (AbbreviationQuery) -> [String]?
