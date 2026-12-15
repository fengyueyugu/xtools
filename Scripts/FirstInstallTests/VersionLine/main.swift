import Foundation

// A four-digit slot for each component preserves all previously shipped build numbers.
let releases = [
    ("0.2.0", 20_000), ("0.2.1", 20_001), ("0.2.9999", 29_999),
    ("0.3.0", 30_000), ("0.3.1", 30_001), ("0.3.2", 30_002),
    ("0.4.0", 40_000), ("0.4.1", 40_001), ("0.10.1", 100_001),
    ("0.9999.9999", 99_999_999), ("1.0.0", 100_000_000), ("1.0.1", 100_000_001),
    ("1.3.1", 100_030_001), ("1.9999.9999", 199_999_999), ("2.0.0", 200_000_000),
    ("9999.9999.9999", 999_999_999_999),
]
var previous = 0
var failures = [String]()
for (version, build) in releases {
    let actual = GitHubSourceUpdate.buildNumber(version)
    if actual != build || build <= previous { failures.append(version) }
    previous = build
}
for value in [
    "0.0.0", "0.1.71", "0.3.01", "0.03.1", "0.3.10000", "0.10000.1",
    "0.3.1-rc", "0.3.1/../", "0.3.1.2", "0.3.1\n", "0.3.1 ",
    "1.0", "1.00.0", "01.0.0", "1.0.00", "1..0", ".1.2", "1.0.-1", "1.+1.2", "v1.0.0",
    "1.0.0-beta.1", "1.0.0+test", "1.0.0/../", "10000.0.0", "99999999999999999999999999999.0.1",
] {
    if GitHubSourceUpdate.buildNumber(value) != nil { failures.append(value) }
}
guard failures.isEmpty else {
    print("Incorrect Swift version decisions:", failures)
    exit(1)
}
print("PASS Swift release parsing, patch zero, major transitions and strict build ordering")
