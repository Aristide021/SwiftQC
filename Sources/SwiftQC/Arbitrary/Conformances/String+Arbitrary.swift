//
//  String+ArbitraryTests.swift
//  SwiftQC
//
//  Created by Sheldon Aristide on 5/12/25.
//  Copyright (c) 2025 Sheldon Aristide. All rights reserved.
//
import Foundation // For Character, String

extension String: Arbitrary {
    public typealias Value = String

    /// Uses a native IR string draw so length is a single shrinkable choice.
    public static var gen: Gen<String> {
        Gen { data in try data.drawString(minSize: 0, maxSize: 100) }
    }

    /// This uses the built-in string shrinker from `Shrinkers.string`.
    public static var shrinker: any Shrinker<String> {
        return Shrinkers.string
    }
}
