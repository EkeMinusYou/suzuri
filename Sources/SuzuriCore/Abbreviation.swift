import Foundation

public struct AbbreviationQuery: Sendable {
  public enum Operation: Sendable {
    case convert, complete
    case register(String)
  }
  public let key: String
  public let app: String
  public let session: UUID
  public let operation: Operation
}

public typealias AbbreviationLookup = (AbbreviationQuery) -> [String]?
