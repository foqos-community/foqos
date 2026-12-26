extension ActiveProfileSyncStore {
  static func publish(session: BlockedProfileSession?, explicitStop: Bool = false) {
    publish(
      session: session?.toSnapshot(),
      profile: session.map { BlockedProfiles.getSnapshot(for: $0.blockedProfile) },
      explicitStop: explicitStop
    )
  }
}
