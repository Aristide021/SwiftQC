// Collect.swift
// SwiftQC — distribution statistics API
//
// These free functions are designed to be called inside `forAll` property closures.
// After a successful run SwiftQC prints a breakdown of how the generated inputs
// were distributed across the categories you defined — making it easy to spot
// generators that are skewed or degenerate.
//
// Academic foundation: MacIver & Donaldson, ECOOP 2020; ICSE 2024 practitioner survey
// (distribution visibility identified as a top missing feature).

/// Records a label for the current test case.
///
/// After a successful property run SwiftQC reports the percentage of test cases
/// that carried each label, ordered from most to least common.
///
/// ```swift
/// await forAll("list reverse") { (arr: [Int]) in
///     collect(arr.isEmpty ? "empty" : arr.count < 10 ? "small" : "large")
///     XCTAssertEqual(arr.reversed().reversed(), arr)
/// }
/// // Distribution for 'list reverse' (100 tests):
/// //   63.0%  small
/// //   32.0%  large
/// //    5.0%  empty
/// ```
public func collect(_ label: String) {
    LabelContext.collector?.add(label)
}

/// Adds `label` to the current test case when `condition` is `true`.
///
/// Equivalent to `if condition { collect(label) }`. Multiple calls per test case
/// are allowed — a test case can belong to several categories simultaneously.
///
/// ```swift
/// await forAll("integer properties") { (n: Int) in
///     classify(n == 0,  "zero")
///     classify(n > 0,   "positive")
///     classify(n < 0,   "negative")
///     classify(n.isMultiple(of: 2), "even")
/// }
/// ```
public func classify(_ condition: Bool, _ label: String) {
    if condition { collect(label) }
}

/// Records the string description of `value` as a label.
///
/// Shorthand for `collect(String(describing: value))`. Useful for collecting
/// discrete values directly — e.g. `label(arr.count)` to see the count distribution.
///
/// ```swift
/// await forAll("array sort") { (arr: [Int]) in
///     label(arr.count)   // records "0", "1", "2", … as labels
///     XCTAssertEqual(arr.sorted(), arr.sorted().sorted())
/// }
/// ```
public func label<T>(_ value: T) {
    collect(String(describing: value))
}
