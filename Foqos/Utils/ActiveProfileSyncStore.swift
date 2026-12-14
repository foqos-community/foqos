import Foundation
import OSLog

enum ActiveProfileSyncStore {
  private static let log = Logger(
    subsystem: "dev.ambitionsoftware.foqos", category: "ActiveProfileSync")

  static func publish(
    session: SharedData.SessionSnapshot?,
    profile: SharedData.ProfileSnapshot?, explicitStop: Bool = false
  ) {
    let store = NSUbiquitousKeyValueStore.default
    let previous = store.data(forKey: ActiveProfileSyncRecord.storeKey).flatMap {
      try? JSONDecoder().decode(ActiveProfileSyncRecord.self, from: $0)
    }
    let record = record(
      session: session, profile: profile, at: Date(), previous: previous, explicitStop: explicitStop
    )
    do {
      let data = try JSONEncoder().encode(record)
      store.set(data, forKey: ActiveProfileSyncRecord.storeKey)
      // Hand off the local update before the monitor callback returns. This is not a delivery acknowledgement.
      let accepted = store.synchronize()
      log.info(
        "Profile sync update: state=\(record.state.rawValue, privacy: .public) bytes=\(data.count) synchronizeAccepted=\(accepted)"
      )
      if !accepted {
        log.error(
          "iCloud did not accept profile synchronization; check availability and entitlements")
      }
    } catch {
      log.error("Could not encode the profile sync record")
    }
  }

  static func record(
    session: SharedData.SessionSnapshot?, profile: SharedData.ProfileSnapshot?, at now: Date,
    previous: ActiveProfileSyncRecord? = nil, explicitStop: Bool = false
  ) -> ActiveProfileSyncRecord {
    let record: ActiveProfileSyncRecord

    if let session, session.endTime == nil,
      let profile, profile.id == session.blockedProfileId, profile.enableMacSync == true
    {
      let state = state(for: session, profile: profile)
      let endsAt: Date?
      let scheduledEndsAt: Date?
      if profile.schedule?.isActive == true && UUID(uuidString: session.tag) == profile.id {
        endsAt = profile.schedule?.endDate(forSessionStartingAt: session.startTime)
        scheduledEndsAt = endsAt
      } else if SessionDeadlineCalculator.isTimer(
        tag: session.tag, strategyID: profile.blockingStrategyId),
        let data = profile.strategyData
      {
        scheduledEndsAt = nil
        endsAt = SessionDeadlineCalculator.timerEnd(
          start: session.startTime,
          duration: TimeInterval(
            StrategyTimerData.toStrategyTimerData(from: data).durationInMinutes * 60))
      } else {
        scheduledEndsAt = nil
        endsAt = nil
      }
      let pauseEndsAt =
        state == .paused
        ? session.pauseStartTime.map {
          SessionDeadlineCalculator.pauseEnd(
            start: $0,
            minutes: StrategyPauseTimerData.toStrategyPauseTimerData(from: profile.strategyData)
              .pauseDurationInMinutes)
        } : nil
      let breakEndsAt =
        state == .breakActive
        ? session.breakStartTime.map {
          SessionDeadlineCalculator.breakEnd(
            start: $0, minutes: profile.breakTimeInMinutes,
            reusable: profile.allowMultipleBreaks ?? false,
            used: session.usedBreakDurationInSeconds ?? 0)
        } : nil
      record = ActiveProfileSyncRecord(
        profileId: profile.id,
        profileName: profile.name,
        sessionId: session.id,
        domains: FilterRules.normalize(profile.domains ?? []),
        domainMode: profile.enableAllowModeDomains ? .allowOnly : .block,
        state: state,
        updatedAt: now, endsAt: endsAt, pauseEndsAt: pauseEndsAt, breakEndsAt: breakEndsAt,
        scheduledEndsAt: scheduledEndsAt, stoppedAt: previous?.stoppedAt,
        scheduledStartsAt: scheduledEndsAt == nil ? nil : session.startTime
      )
    } else {
      record = ActiveProfileSyncRecord(
        profileId: nil,
        profileName: nil,
        sessionId: nil,
        domains: [],
        domainMode: .block,
        state: .inactive,
        updatedAt: now,
        stoppedAt: explicitStop
          ? now : (previous.map { $0.state == .inactive ? $0.stoppedAt : now } ?? nil)
      )
    }
    return record
  }

  static func scheduleRecord(
    profiles: [SharedData.ProfileSnapshot], timeZone: TimeZone,
    previous: ScheduleSyncRecord? = nil, at now: Date = Date()
  )
    -> ScheduleSyncRecord
  {
    let sameTimeZone = previous?.timeZoneIdentifier == timeZone.identifier
    let previousOccurrences = previous?.occurrences(around: now, after: nil) ?? []
    let currentProfileID = ScheduleSyncRecord.current(in: previousOccurrences, at: now)?.entry
      .profileId
    var consumedOrder = previous?.consumedOrder(at: now, from: previousOccurrences)
    if !sameTimeZone, let order = consumedOrder,
      let oldZone = previous.flatMap({ TimeZone(identifier: $0.timeZoneIdentifier) })
    {
      var oldCalendar = Calendar(identifier: .gregorian)
      oldCalendar.timeZone = oldZone
      var newCalendar = Calendar(identifier: .gregorian)
      newCalendar.timeZone = timeZone
      let components = oldCalendar.dateComponents(
        [.year, .month, .day, .hour, .minute, .second], from: order.start)
      if let shifted = newCalendar.date(from: components) {
        // A shifted start still in the future has not happened in the new zone.
        consumedOrder = .init(
          start: max(order.start, min(shifted, now)), profileId: order.profileId)
      }
    }
    let entries = profiles.compactMap { profile -> ScheduleSyncRecord.Entry? in
      guard profile.enableMacSync == true, let schedule = profile.schedule, schedule.isActive else {
        return nil
      }
      let weekdays = schedule.days.map(\.rawValue).sorted()
      let previousEntry =
        previous?.timeZoneIdentifier == timeZone.identifier
        ? previous?.entries.first { $0.profileId == profile.id } : nil
      let unchanged =
        previousEntry.map {
          currentProfileID == profile.id && $0.weekdays == weekdays
            && $0.startHour == schedule.startHour
            && $0.startMinute == schedule.startMinute && $0.endHour == schedule.endHour
            && $0.endMinute == schedule.endMinute
        } ?? false
      let threshold =
        unchanged
        ? previousEntry!.eligibleAfter
        : max(
          profile.createdAt,
          ScheduleDateMath.eligibleStartThreshold(
            updatedAt: schedule.updatedAt, profileCreatedAt: .distantPast,
            registeredAt: schedule.registeredAt))
      return ScheduleSyncRecord.Entry(
        profileId: profile.id, profileName: profile.name,
        domains: FilterRules.normalize(profile.domains ?? []),
        domainMode: profile.enableAllowModeDomains ? .allowOnly : .block,
        weekdays: weekdays, startHour: schedule.startHour,
        startMinute: schedule.startMinute, endHour: schedule.endHour, endMinute: schedule.endMinute,
        eligibleAfter: threshold)
    }.sorted { $0.profileId.uuidString < $1.profileId.uuidString }
    return ScheduleSyncRecord(
      timeZoneIdentifier: timeZone.identifier, entries: entries, consumedOrder: consumedOrder)
  }

  private struct ScheduleVersionHeader: Decodable {
    let version: Int?
  }

  static func scheduleData(
    profiles: [SharedData.ProfileSnapshot], timeZone: TimeZone, previousData: Data?, at now: Date
  ) throws -> Data? {
    if let previousData,
      let header = try? JSONDecoder().decode(ScheduleVersionHeader.self, from: previousData),
      let version = header.version, version > ScheduleSyncRecord.currentVersion
    {
      return nil
    }
    let previous = previousData.flatMap {
      try? JSONDecoder().decode(ScheduleSyncRecord.self, from: $0)
    }
    let record = scheduleRecord(profiles: profiles, timeZone: timeZone, previous: previous, at: now)
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    let data = try encoder.encode(record)
    return data == previousData ? nil : data
  }

  static func publishSchedules() {
    let store = NSUbiquitousKeyValueStore.default
    do {
      guard
        let data = try scheduleData(
          profiles: Array(SharedData.profileSnapshots.values), timeZone: .current,
          previousData: store.data(forKey: ScheduleSyncRecord.storeKey), at: Date())
      else { return }
      store.set(data, forKey: ScheduleSyncRecord.storeKey)
      _ = store.synchronize()
    } catch {
      log.error("Could not encode schedule sync record")
    }
  }

  private static func state(
    for session: SharedData.SessionSnapshot,
    profile: SharedData.ProfileSnapshot
  ) -> ActiveProfileSyncRecord.State {
    if session.pauseStartTime != nil && session.pauseEndTime == nil {
      return .paused
    }

    if profile.enableBreaks,
      profile.blockingStrategyId != SoftUnblockSessionLifecycleHandler.nfcStrategyId,
      profile.blockingStrategyId != SoftUnblockSessionLifecycleHandler.qrStrategyId,
      session.breakStartTime != nil && session.breakEndTime == nil
    {
      return .breakActive
    }

    return .active
  }
}
