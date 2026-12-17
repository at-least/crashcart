import Keep
import Testing

@Test func aGroupsFirstReportsInAReleaseKeepTheirBodies() {
  let kept = (1...5).map {
    keepsBody(reportsInRelease: $0, keptThisHour: 9)
  }
  #expect(kept == [true, true, true, false, false])
}

@Test func pastThemTwoAnHourKeepTheirs() {
  #expect(keepsBody(reportsInRelease: 9, keptThisHour: 0))
  #expect(keepsBody(reportsInRelease: 9, keptThisHour: 1))
  #expect(!keepsBody(reportsInRelease: 9, keptThisHour: 2))
}
