import Keep
import Testing

@Test func aGroupsFirstReportsInAReleaseKeepTheirBodies() {
  let kept = (1...5).map {
    keepsBody(reportsInRelease: $0, installKept: false, keptThisHour: 9)
  }
  #expect(kept == [true, true, true, false, false])
}

@Test func pastThemTwoAnHourFromAKeptInstallKeepTheirs() {
  #expect(keepsBody(reportsInRelease: 9, installKept: true, keptThisHour: 0))
  #expect(keepsBody(reportsInRelease: 9, installKept: true, keptThisHour: 1))
  #expect(!keepsBody(reportsInRelease: 9, installKept: true, keptThisHour: 2))
  #expect(!keepsBody(reportsInRelease: 9, installKept: false, keptThisHour: 0))
}

@Test func aProjectKeepsItsFirstHundredInstallsADay() {
  #expect(keepsInstall(alreadyKept: false, keptToday: 99))
  #expect(!keepsInstall(alreadyKept: false, keptToday: 100))
  #expect(keepsInstall(alreadyKept: true, keptToday: 100))
}
