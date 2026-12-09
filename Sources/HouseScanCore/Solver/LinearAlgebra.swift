import Foundation

/// Small dense linear algebra, enough for the correction solver's normal equations.
///
/// A level's system is a few hundred unknowns at most, so dense factorisation is ample
/// and avoids pulling in a third-party solver.
public enum LinearAlgebra {
    /// Solves `A x = b` for a symmetric positive-definite `A` by Cholesky factorisation.
    /// Returns nil when `A` is not positive-definite, so the caller can add damping.
    public static func solveSPD(_ a: [[Double]], _ b: [Double]) -> [Double]? {
        let n = b.count
        guard a.count == n, a.allSatisfy({ $0.count == n }) else { return nil }
        guard let l = cholesky(a) else { return nil }

        // Forward substitution: L y = b
        var y = [Double](repeating: 0, count: n)
        for i in 0..<n {
            var sum = b[i]
            for k in 0..<i { sum -= l[i][k] * y[k] }
            guard abs(l[i][i]) > 1e-300 else { return nil }
            y[i] = sum / l[i][i]
        }
        // Back substitution: Lᵀ x = y
        var x = [Double](repeating: 0, count: n)
        for i in stride(from: n - 1, through: 0, by: -1) {
            var sum = y[i]
            for k in (i + 1)..<n { sum -= l[k][i] * x[k] }
            x[i] = sum / l[i][i]
        }
        return x.allSatisfy(\.isFinite) ? x : nil
    }

    /// Lower-triangular Cholesky factor, or nil when the matrix is not positive-definite.
    public static func cholesky(_ a: [[Double]]) -> [[Double]]? {
        let n = a.count
        var l = [[Double]](repeating: [Double](repeating: 0, count: n), count: n)
        for i in 0..<n {
            for j in 0...i {
                var sum = a[i][j]
                for k in 0..<j { sum -= l[i][k] * l[j][k] }
                if i == j {
                    if sum <= 0 { return nil }
                    l[i][j] = sum.squareRoot()
                } else {
                    guard abs(l[j][j]) > 1e-300 else { return nil }
                    l[i][j] = sum / l[j][j]
                }
            }
        }
        return l
    }

    /// Gaussian elimination with partial pivoting, for systems Cholesky rejects.
    public static func solveLU(_ a: [[Double]], _ b: [Double]) -> [Double]? {
        let n = b.count
        var m = a
        var rhs = b
        for col in 0..<n {
            // Pivot on the largest remaining magnitude in this column.
            var pivot = col
            for r in (col + 1)..<n where abs(m[r][col]) > abs(m[pivot][col]) { pivot = r }
            if abs(m[pivot][col]) < 1e-14 { return nil }
            if pivot != col {
                m.swapAt(pivot, col)
                rhs.swapAt(pivot, col)
            }
            let d = m[col][col]
            for r in (col + 1)..<n {
                let f = m[r][col] / d
                if f == 0 { continue }
                for c in col..<n { m[r][c] -= f * m[col][c] }
                rhs[r] -= f * rhs[col]
            }
        }
        var x = [Double](repeating: 0, count: n)
        for i in stride(from: n - 1, through: 0, by: -1) {
            var sum = rhs[i]
            for c in (i + 1)..<n { sum -= m[i][c] * x[c] }
            x[i] = sum / m[i][i]
        }
        return x.allSatisfy(\.isFinite) ? x : nil
    }

    /// Median of absolute values; used to judge which residuals stand out.
    public static func medianAbsolute(_ values: [Double]) -> Double {
        guard !values.isEmpty else { return 0 }
        let sorted = values.map(abs).sorted()
        let mid = sorted.count / 2
        return sorted.count % 2 == 0 ? (sorted[mid - 1] + sorted[mid]) / 2 : sorted[mid]
    }
}

extension LinearAlgebra {
    /// Inverts a symmetric positive-definite matrix by solving against each unit vector.
    ///
    /// Used for the parameter covariance after a least-squares fit, where the matrix is the
    /// normal matrix JᵀWJ. Falls back to LU if the Cholesky factorisation fails, which it
    /// can when a node is barely constrained.
    public static func invertSPD(_ a: [[Double]]) -> [[Double]]? {
        let n = a.count
        guard n > 0, a.allSatisfy({ $0.count == n }) else { return nil }
        var inverse = [[Double]](repeating: [Double](repeating: 0, count: n), count: n)
        for column in 0..<n {
            var unit = [Double](repeating: 0, count: n)
            unit[column] = 1
            guard let solution = solveSPD(a, unit) ?? solveLU(a, unit) else { return nil }
            for row in 0..<n { inverse[row][column] = solution[row] }
        }
        return inverse
    }
}
