//
//  Int+Arbitrary.swift
//  SwiftQC
//
//  Created by Sheldon Aristide on 5/12/25.
//  Copyright (c) 2025 Sheldon Aristide. All rights reserved.
//

extension Int: Arbitrary {
    public typealias Value = Int

    /// Generates integers across the full `Int` range, shrinking towards 0.
    public static var gen: Gen<Int> {
        Gen { data in try data.drawInt(in: Int.min...Int.max, shrinkTowards: 0) }
    }

    public static var shrinker: any Shrinker<Int> { IntShrinker() }
}
