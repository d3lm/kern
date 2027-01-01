import Testing

@testable import KernCore

struct ScriptedTemperatures: TemperatureSource {
  let log: SensorLog
  var reads: [Result<[String: Double], SensorError>]

  mutating func open(keys: [String]) throws(SensorError) {
    log.record("open \(keys.joined(separator: " "))")
  }

  mutating func read() throws(SensorError) -> [String: Double] {
    log.record("read")

    guard !reads.isEmpty else {
      Issue.record("unexpected read()")
      throw SensorError("unscripted read")
    }

    return try reads.removeFirst().get()
  }

  mutating func close() {
    log.record("close")
  }
}

private let liveMap = CPUTemperatureMap.forChip(ChipIdentifier.current)

struct TemperatureSensorTests {
  static let m1Max = ChipIdentity.recognized(Chip(family: .m1, variant: .max))
  static let m1MaxSensors = ["Tp01", "Tp05", "Tp09", "Tp0D", "Tp0H", "Tp0L", "Tp0P", "Tp0T", "Tp0X", "Tp0b"]

  static let m4Sensors = [
    "Te05", "Te09", "Te0H", "Te0S", "Tp01", "Tp05", "Tp09", "Tp0D", "Tp0V", "Tp0Y", "Tp0b", "Tp0e",
  ]

  let log = SensorLog()
  let failure = SensorError("SMC key Tp01 returned result 0x84")

  func startedProvider(chip: ChipIdentity = m1Max, _ reads: [Result<[String: Double], SensorError>]) async
    -> MetricProvider
  {
    let sensor = TemperatureSensor(chip: chip, temperatures: ScriptedTemperatures(log: log, reads: reads))
    let provider = MetricProvider(sensor: sensor)

    await provider.start()

    return provider
  }

  func startedProvider(_ reads: [[String: Double]]) async -> MetricProvider {
    await startedProvider(reads.map { .success($0) })
  }

  /// Every sensor at the same temperature, so the CPU's range is that one temperature.
  func celsius(_ value: Double) -> MetricValue {
    MetricValue(value, .celsius, temperatures: [PartTemperature(part: .cpu, coolest: value, hottest: value)])
  }

  func m1Max(at celsius: Double, _ overrides: [String: Double] = [:]) -> [String: Double] {
    Dictionary(uniqueKeysWithValues: Self.m1MaxSensors.map { ($0, celsius) }).merging(overrides) { $1 }
  }

  @Test func m1MaxOpensExactlyItsVerifiedCPUSensors() async {
    _ = await startedProvider([m1Max(at: 50)])

    #expect(log.all == ["open " + Self.m1MaxSensors.joined(separator: " ")])
  }

  @Test func readingIsTheHottestVerifiedSensorInCelsius() async {
    let provider = await startedProvider([m1Max(at: 60, ["Tp09": 64, "Tp0H": 71.5])])

    let sample = await provider.sample()

    #expect(
      sample.state
        == .valid(
          MetricValue(71.5, .celsius, temperatures: [PartTemperature(part: .cpu, coolest: 60, hottest: 71.5)])))

    #expect(sample.source == SourceID("temperature.smc.cpu"))
    #expect(sample.quantity == .temperature)
    #expect(await provider.lastSuccessfulSample == sample)
  }

  /// The sensors outside the map are hotter than the ones in it, or the test would pass even if they were read.
  @Test func sensorsOutsideTheMapDoNotContributeToTheValue() async {
    let provider = await startedProvider([m1Max(at: 60, ["TB0T": 125, "TH0x": 110, "TaLP": 90, "Tg05": 99])])

    #expect(await provider.sample().state == .valid(celsius(60)))
  }

  @Test(arguments: [
    ChipIdentity.recognized(Chip(family: .m1, variant: .base)),
    .recognized(Chip(family: .m1, variant: .pro)),
    .recognized(Chip(family: .m1, variant: .ultra)),
    .recognized(Chip(family: .m2, variant: .max)),
    .recognized(Chip(family: .m4, variant: .pro)),
    .recognized(Chip(family: .m4, variant: .max)),
    .recognized(Chip(family: .m4, variant: .ultra)),
    .recognized(Chip(family: .m5, variant: .pro)),
    .unrecognized(brandString: "Apple M6 Max"),
    .unrecognized(brandString: nil),
  ])
  func chipWithoutAValidatedMapIsUnavailableAndReadsNoSensors(chip: ChipIdentity) async {
    let provider = await startedProvider(chip: chip, [.success(m1Max(at: 50))])

    guard case .unavailable(let error) = await provider.availability else {
      Issue.record("expected the provider to be unavailable after start")
      return
    }

    let sample = await provider.sample()

    #expect(sample.state == .unavailable(.sensorFailed(error)))
    #expect(log.all.isEmpty)
  }

  @Test(arguments: [0, 9.99, 130.01, -40, 1_000, .nan, .infinity, -.infinity])
  func implausibleValueIsRejected(celsius: Double) async {
    let provider = await startedProvider([m1Max(at: 60, ["Tp0P": celsius])])

    let sample = await provider.sample()

    guard case .unavailable(.sensorFailed(let error)) = sample.state else {
      Issue.record("expected a rejected reading, got \(sample.state)")
      return
    }

    #expect(error.description.contains("Tp0P"))
    #expect(await provider.lastSuccessfulSample == nil)
  }

  @Test func valuesAtTheEdgesOfThePlausibleRangeAreAccepted() async {
    let provider = await startedProvider([m1Max(at: 10), m1Max(at: 10, ["Tp0b": 130])])

    #expect(await provider.sample().state == .valid(celsius(10)))
    #expect(await provider.sample().value?.temperatures == [PartTemperature(part: .cpu, coolest: 10, hottest: 130)])
  }

  @Test func readMissingASensorFails() async {
    var reading = m1Max(at: 60)

    reading["Tp0T"] = nil

    let provider = await startedProvider([reading])

    let sample = await provider.sample()

    guard case .unavailable(.sensorFailed(let error)) = sample.state else {
      Issue.record("expected a failed read, got \(sample.state)")
      return
    }

    #expect(error.description.contains("Tp0T"))
  }

  @Test func failedReadIsUnavailableAndTheNextReadRecovers() async {
    let provider = await startedProvider([.failure(failure), .success(m1Max(at: 55))])

    let failed = await provider.sample()

    #expect(failed.state == .unavailable(.sensorFailed(failure)))
    #expect(await provider.errorState == failure)

    let recovered = await provider.sample()

    #expect(recovered.state == .valid(celsius(55)))
    #expect(await provider.errorState == nil)
  }

  @Test func samplesReadTheMapsSensorsWithoutRediscoveringThem() async {
    let provider = await startedProvider([m1Max(at: 50), m1Max(at: 51), m1Max(at: 52)])

    for _ in 0..<3 {
      _ = await provider.sample()
    }

    await provider.stop()

    #expect(log.all == ["open " + Self.m1MaxSensors.joined(separator: " "), "read", "read", "read", "close"])
  }

  @Test(arguments: ["Te0S", "Tp0b"]) func m4UsesTheHottestCPUReadingAndIgnoresTheGPU(hottest: String) async {
    var readings = Dictionary(uniqueKeysWithValues: Self.m4Sensors.map { ($0, 48.0) })

    readings[hottest] = 72.5
    readings["Tg0C"] = 95

    let provider = await startedProvider(chip: ChipIdentity(brandString: "Apple M4"), [.success(readings)])
    let sample = await provider.sample()

    #expect(log.all == ["open " + Self.m4Sensors.joined(separator: " "), "read"])

    #expect(
      sample.state
        == .valid(
          MetricValue(72.5, .celsius, temperatures: [PartTemperature(part: .cpu, coolest: 48, hottest: 72.5)])))
  }

  @Test func onlyTheM1MaxAndBaseM4HaveValidatedSensorMaps() {
    let m1Max = Chip(family: .m1, variant: .max)

    let m4 = Chip(family: .m4, variant: .base)

    #expect(Set(CPUTemperatureMap.validated.keys) == [m1Max, m4])
    #expect(CPUTemperatureMap.validated[m4] == CPUTemperatureMap(sensors: Self.m4Sensors, aggregation: .maximum))
    #expect(CPUTemperatureMap.validated[m1Max] == CPUTemperatureMap(sensors: Self.m1MaxSensors, aggregation: .maximum))
  }

  @Test(.enabled(if: liveMap != nil)) func smcReadsEveryMappedSensorWithinThePlausibleRange() throws {
    var smc = SMCTemperatures()

    let keys = try #require(liveMap).sensors

    try smc.open(keys: keys)

    defer { smc.close() }

    let reading = try smc.read()

    #expect(reading.keys.sorted() == keys.sorted())
    #expect(reading.values.allSatisfy { (10...130).contains($0) })
  }

  @Test(.enabled(if: liveMap != nil), arguments: ["Tzz9", "#KEY", "TG0B", "Tp0"])
  func smcRefusesKeysThatAreMissingOrNotFloatTemperatures(key: String) {
    var smc = SMCTemperatures()

    defer { smc.close() }

    #expect(throws: SensorError.self) { try smc.open(keys: ["Tp01", key]) }
  }

  @Test(.enabled(if: liveMap != nil)) func liveSensorGivesAPlausibleCelsiusReading() throws {
    var sensor = TemperatureSensor(chip: ChipIdentifier.current)

    try sensor.open()

    defer { sensor.close() }

    guard case .value(let reading) = try sensor.read() else {
      Issue.record("expected a value from the first read")
      return
    }

    #expect(reading.unit == .celsius)
    #expect((10...130).contains(reading.value))
  }

  @Test(.enabled(if: liveMap != nil)) func surveyListsTheMapsSensorsAmongEveryTemperature() throws {
    var survey = try TemperatureSurvey()

    defer { survey.close() }

    let reading = try survey.read()

    let keys = try #require(liveMap).sensors

    #expect(Set(keys).isSubset(of: survey.sensors))
    #expect(survey.sensors.count > keys.count)
    #expect(reading.keys.sorted() == survey.sensors.sorted())
  }
}
