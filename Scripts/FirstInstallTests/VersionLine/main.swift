import Foundation

for (version, build) in [
    ("0.2.1", 20001), ("0.2.9999", 29999), ("0.3.1", 30001),
    ("0.3.2", 30002), ("0.4.1", 40001), ("0.10.1", 100001),
] {
    precondition(GitHubSourceUpdate.buildNumber(version) == build, "Invalid build number for \(version)")
}
for value in [
    "0.1.71", "0.3.0", "0.3.01", "0.03.1", "0.3.10000", "0.10000.1",
    "0.3.1-rc", "1.3.1", "0.3.1/../", "0.3.1.2", "0.3.1\n", "0.3.1 ",
] {
    precondition(GitHubSourceUpdate.buildNumber(value) == nil, "Accepted invalid version")
}
print("PASS Swift release parsing and cross-series build ordering")
