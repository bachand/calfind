import ArgumentParser
import CalfindKit
import Foundation

// MARK: - Search

public struct Search: AsyncParsableCommand {

  // MARK: Lifecycle

  public init() { }

  // MARK: Public

  public static let configuration = CommandConfiguration(
    commandName: "search",
    abstract: "Search CalDAV calendar events.",
  )

  public mutating func run() async throws {
    let searchQuery: SearchQuery
    let range: ClosedRange<Date>
    let timeZone: TimeZone
    let rangeEnd: LocalDateRangeEnd

    if throughMonthEnd {
      guard to == nil else {
        throw ValidationError("Provide either an end date or --through-month-end, not both.")
      }
      rangeEnd = .endOfMonth
    } else {
      guard let to else {
        throw ValidationError("Provide an end date or use --through-month-end.")
      }
      rangeEnd = .date(to)
    }

    do {
      timeZone = try resolvedTimeZone()
      let calendar = Self.calendar(timeZone: timeZone)
      searchQuery = try SearchQuery(query)
      range = try ClosedRange<Date>(localDateFrom: from, through: rangeEnd, calendar: calendar)
    } catch let error as CalfindValidationError {
      throw ValidationError(error.description)
    }

    let credentials: CalDavCredentials
    do { credentials = try calDavCredentials() }
    catch let error as CredentialsError { throw ValidationError(error.description) }

    let occurrences = try await CalDavSearch().occurrences(
      credentials: credentials,
      query: searchQuery,
      range: range,
      options: SearchOptions(caseSensitive: caseSensitive),
    )
    guard !occurrences.isEmpty else {
      Output.writeLine("No matching events found.")
      return
    }
    let formatter = CalDavEventFormatter(timeZone: timeZone, dateOnly: dateOnly)
    for occurrence in occurrences {
      Output.writeLine(formatter.line(for: occurrence, showingDuration: showDuration))
      if showLocation, let locationLine = formatter.locationLine(for: occurrence, showingDuration: showDuration) {
        Output.writeLine(locationLine)
      }
    }
  }

  // MARK: Internal

  @Argument(help: ArgumentHelp(stringLiteral: "Text to search for."))
  var query: String
  @Argument(help: ArgumentHelp(stringLiteral: "Start date in YYYY-MM-DD format."))
  var from: String
  @Argument(help: ArgumentHelp(stringLiteral: "End date in YYYY-MM-DD format."))
  var to: String?
  @Flag(name: .long, help: ArgumentHelp(stringLiteral: "Search from the start date through the last day of that month."))
  var throughMonthEnd = false
  @Option(name: .long, help: ArgumentHelp(stringLiteral: "CalDAV calendar collection URL."))
  var caldavURL: String?
  @Option(name: .long, help: ArgumentHelp(stringLiteral: "CalDAV username."))
  var caldavUsername: String?
  @Option(name: .long, help: ArgumentHelp(stringLiteral: "Saved calendar name."))
  var calendar: String?
  @Flag(name: .long, help: ArgumentHelp(stringLiteral: "Read the CalDAV app-specific password from standard input."))
  var passwordStdin = false
  @Flag(name: .long, help: ArgumentHelp(stringLiteral: "Match query text case-sensitively."))
  var caseSensitive = false
  @Flag(name: .long, help: ArgumentHelp(stringLiteral: "Print each event's location below its title."))
  var showLocation = false
  @Flag(name: .long, help: ArgumentHelp(stringLiteral: "Include each event's duration before its title."))
  var showDuration = false
  @Flag(name: .long, help: ArgumentHelp(stringLiteral: "Print only each matching event's date, without its time or title."))
  var dateOnly = false
  @Option(
    name: .long,
    help: ArgumentHelp(
      stringLiteral: "IANA time zone used for date arguments and output, such as America/Los_Angeles. Defaults to the system time zone."
    ),
  )
  var timeZone: String?

  // MARK: Private

  private static func calendar(timeZone: TimeZone) -> Calendar {
    var calendar = Calendar.current
    calendar.timeZone = timeZone
    return calendar
  }

  private func resolvedTimeZone() throws -> TimeZone {
    guard let timeZone = timeZone?.trimmingCharacters(in: .whitespacesAndNewlines), !timeZone.isEmpty else {
      return .current
    }
    return try TimeZone(validatingIdentifier: timeZone)
  }

  private func calDavCredentials() throws -> CalDavCredentials {
    let resolver = try CredentialResolver.live(stdinPasswordReader: { try StandardInputPasswordReader.readPassword() })
    return try resolver.resolve(input: SearchCredentialInput(
      url: caldavURL,
      username: caldavUsername,
      passwordFromStdin: passwordStdin,
      calendar: calendar,
    ))
  }
}

// MARK: - CalDavEventFormatter

private struct CalDavEventFormatter {

  // MARK: Lifecycle

  init(timeZone: TimeZone, dateOnly: Bool) {
    self.dateOnly = dateOnly
    dateFormatter = DateFormatter()
    dateFormatter.locale = .current
    dateFormatter.timeZone = timeZone
    dateFormatter.dateFormat = dateOnly ? "yyyy-MM-dd" : "yyyy-MM-dd HH:mm"
  }

  // MARK: Internal

  func line(for occurrence: CalDavOccurrence, showingDuration: Bool) -> String {
    let dateAndTime = dateFormatter.string(from: occurrence.startDate)
    guard !dateOnly else { return dateAndTime }

    let title = Output.oneLine(occurrence.title ?? "(Untitled)")
    return "\(dateAndTime)  \(durationText(for: occurrence, showingDuration: showingDuration))\(title)"
  }

  func locationLine(for occurrence: CalDavOccurrence, showingDuration: Bool) -> String? {
    guard !dateOnly else { return nil }
    guard let location = occurrence.location?.trimmingCharacters(in: .whitespacesAndNewlines), !location.isEmpty else {
      return nil
    }
    let prefix = "\(dateFormatter.string(from: occurrence.startDate))  \(durationText(for: occurrence, showingDuration: showingDuration))"
    return String(repeating: " ", count: prefix.count) + Output.oneLine(location)
  }

  // MARK: Private

  private let dateFormatter: DateFormatter
  private let dateOnly: Bool

  private static func formatDuration(_ duration: TimeInterval) -> String? {
    guard duration.isFinite, duration >= 0, duration < Double(Int.max) else {
      return nil
    }

    var remaining = Int(duration.rounded())
    let units: [(seconds: Int, symbol: String)] = [
      (24 * 60 * 60, "d"),
      (60 * 60, "h"),
      (60, "m"),
      (1, "s"),
    ]
    var parts = [String]()
    for unit in units {
      let value = remaining / unit.seconds
      if value > 0 {
        parts.append("\(value)\(unit.symbol)")
        remaining %= unit.seconds
      }
    }
    return parts.isEmpty ? "0s" : parts.joined(separator: " ")
  }

  private func durationText(for occurrence: CalDavOccurrence, showingDuration: Bool) -> String {
    guard showingDuration, let duration = occurrence.duration, let formatted = Self.formatDuration(duration) else {
      return ""
    }
    return "(\(formatted))  "
  }

}
