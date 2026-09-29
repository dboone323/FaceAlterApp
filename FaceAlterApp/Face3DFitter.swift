import CoreGraphics

/// Fits a `Face3DModel.Pose` (6-DoF) to 2D landmarks via Levenberg–Marquardt.
///
/// This is the same reprojection-error minimization that drives real 3DMM face
/// fitting, scoped to a small, robust anchor set (eyes, nose, mouth corners)
/// instead of a full PCA model. Given 5 canonical 3D anchors on the frontal mesh
/// and their observed 2D positions in the live frame, we iteratively solve for
/// the pose that makes the projected anchors land on the observations. Because
/// the anchors live on a *perspective* mesh, the recovered pose is a true 3D
/// head orientation — not the heuristic 2D guess `HeadPoseEstimator` produces.
struct Face3DFitter {

    /// Canonical 3D anchors (frontal space) used as correspondence points.
    /// Order matches `observed` landmarks passed to `fit`.
    static let anchors: [Face3DModel.Vertex3D] = [
        Face3DModel.Vertex3D(x: -0.35, y:  0.30, z: 0.30), // left eye center
        Face3DModel.Vertex3D(x:  0.35, y:  0.30, z: 0.30), // right eye center
        Face3DModel.Vertex3D(x:  0.0,  y: -0.05, z: 0.35), // nose tip
        Face3DModel.Vertex3D(x: -0.40, y: -0.55, z: 0.15), // left mouth corner
        Face3DModel.Vertex3D(x:  0.40, y: -0.55, z: 0.15), // right mouth corner
    ]

    /// Fits the pose that best maps the canonical anchors onto `observed`.
    /// - Parameters:
    ///   - observed: 5 observed 2D points in the SAME order as `anchors`, in
    ///     pixels with a top-left raster origin (matching `Face3DModel.project`
    ///     output). Every coordinate must be finite; non-finite input returns nil.
    ///   - size: image size in pixels (for the projection). Must be positive
    ///     and finite.
    ///   - iterations: Levenberg–Marquardt iterations (default 40 is plenty
    ///     for convergence; the loop also exits early when a step stops
    ///     reducing the error).
    /// - Returns: fitted pose, or nil if inputs are malformed.
    ///
    /// Initialization and projection assume the fixed camera in
    /// `Face3DModel.project` (`f = 1.5`, `dist = 3.0`): x shifts scale with
    /// the image *width*, y shifts with the image *height*.
    static func fit(observed: [CGPoint], size: CGSize, iterations: Int = 40) -> Face3DModel.Pose? {
        guard observed.count == anchors.count else { return nil }
        // Non-finite observations (NaN/Inf from a broken detector) would
        // poison the centroid, the Jacobian, and every subsequent solve.
        for p in observed {
            guard p.x.isFinite, p.y.isFinite else { return nil }
        }
        guard size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0 else { return nil }

        var pose = Face3DModel.Pose()
        // Initialize translation/scale from the centroid + spread of observations
        // so the solver starts close. The projection maps a normalized unit to
        // ~f/dist * 0.5 * extent pixels, so invert that factor here (a naive
        // span/h init is ~5x too small and makes the solver diverge).
        let cx = observed.map { $0.x }.reduce(0, +) / CGFloat(observed.count)
        let cy = observed.map { $0.y }.reduce(0, +) / CGFloat(observed.count)
        let span = observed.map { hypot($0.x - cx, $0.y - cy) }.reduce(0, +) / CGFloat(observed.count)
        let h = Float(size.height)
        let w = Float(size.width)
        // x and y are scaled by their OWN pixel extents in `project`
        // (0.5*w vs 0.5*h), so the seeds need separate factors — using the
        // height factor for tx mis-seeds horizontal translation on
        // non-square frames.
        let projFactorX = (1.5 / 3.0) * 0.5 * w   // f/dist * 0.5w
        let projFactorY = (1.5 / 3.0) * 0.5 * h   // f/dist * 0.5h
        // Mean canonical anchor radius (~0.5) maps to projFactorY*scale pixels.
        pose.scale = max(0.3, min(2.5, Float(span) / (0.5 * projFactorY)))
        // tx shifts the projection by tx * (f/dist) * 0.5w pixels, ty by
        // ty * (f/dist) * 0.5h pixels (y negated in projection).
        pose.tx = (Float(cx) - 0.5 * w) / projFactorX
        pose.ty = -(Float(cy) - 0.5 * h) / projFactorY   // y negated in projection

        // Levenberg-Marquardt over [yaw, pitch, roll, tx, ty, scale]: adaptive
        // damping + only accept steps that reduce reprojection error, so real
        // (noisy) landmark inputs can't make the solver diverge.
        var lambda: Float = 1e-2
        var currentErr = reprojError(pose, observed: observed, size: size)
        for _ in 0..<iterations {
            var J = [[Float]](repeating: [Float](repeating: 0, count: 6), count: observed.count * 2)
            var r = [Float](repeating: 0, count: observed.count * 2)
            let eps: Float = 1e-3

            for (i, anchor) in anchors.enumerated() {
                let proj = Face3DModel.project(anchor, pose: pose, size: size)
                r[2 * i]     = Float(proj.x - observed[i].x)
                r[2 * i + 1] = Float(proj.y - observed[i].y)

                // Numerical Jacobian: perturb each parameter, re-project.
                let params: [(inout Face3DModel.Pose) -> Void] = [
                    { $0.yaw += eps }, { $0.pitch += eps }, { $0.roll += eps },
                    { $0.tx += eps }, { $0.ty += eps }, { $0.scale += eps }
                ]
                for (j, mutate) in params.enumerated() {
                    var p2 = pose
                    mutate(&p2)
                    let pp = Face3DModel.project(anchor, pose: p2, size: size)
                    J[2 * i][j]     = (Float(pp.x) - Float(proj.x)) / eps
                    J[2 * i + 1][j] = (Float(pp.y) - Float(proj.y)) / eps
                }
            }

            // Normal equations JᵀJ and -Jᵀr.
            var A = [[Float]](repeating: [Float](repeating: 0, count: 6), count: 6)
            var b = [Float](repeating: 0, count: 6)
            for i in 0..<6 {
                for j in 0..<6 {
                    var s: Float = 0
                    for k in 0..<r.count { s += J[k][i] * J[k][j] }
                    A[i][j] = s
                }
                var sb: Float = 0
                for k in 0..<r.count { sb += J[k][i] * r[k] }
                b[i] = -sb
            }

            // Try the LM step; increase damping until it reduces error (or give up).
            var accepted = false
            for _ in 0..<6 {
                var Ad = A
                for i in 0..<6 { Ad[i][i] += lambda * A[i][i] + 1e-6 }
                guard let delta = solve(A: Ad, b: b) else { lambda *= 10; continue }
                var trial = pose
                trial.yaw   += clampStep(delta[0], 0.3)
                trial.pitch += clampStep(delta[1], 0.3)
                trial.roll  += clampStep(delta[2], 0.3)
                trial.tx    += clampStep(delta[3], 1.0)
                trial.ty    += clampStep(delta[4], 1.0)
                trial.scale += clampStep(delta[5], 0.3)
                trial.scale = max(0.2, min(3.0, trial.scale))
                let trialErr = reprojError(trial, observed: observed, size: size)
                if trialErr < currentErr {
                    pose = trial
                    currentErr = trialErr
                    lambda = max(1e-4, lambda * 0.5)
                    accepted = true
                    break
                } else {
                    lambda *= 10
                }
            }
            if !accepted { break }   // converged / stuck
        }
        return pose
    }

    /// Clamp a single parameter step to keep LM from taking wild jumps.
    private static func clampStep(_ v: Float, _ limit: Float) -> Float {
        max(-limit, min(limit, v))
    }

    /// Sum of squared reprojection error for a pose (the LM objective).
    private static func reprojError(_ pose: Face3DModel.Pose, observed: [CGPoint], size: CGSize) -> Float {
        var e: Float = 0
        for (i, anchor) in anchors.enumerated() {
            let p = Face3DModel.project(anchor, pose: pose, size: size)
            let dx = Float(p.x - observed[i].x)
            let dy = Float(p.y - observed[i].y)
            e += dx * dx + dy * dy
        }
        return e
    }

    /// Solves A x = b for a 6x6 system via Gaussian elimination with partial
    /// pivoting. Returns nil if singular.
    private static func solve(A: [[Float]], b: [Float]) -> [Float]? {
        let n = 6
        var M = (0..<n).map { i in (0..<(n + 1)).map { j in j < n ? A[i][j] : b[i] } }
        for col in 0..<n {
            var pivot = col
            for r in (col + 1)..<n where abs(M[r][col]) > abs(M[pivot][col]) { pivot = r }
            if abs(M[pivot][col]) < 1e-9 { return nil }
            M.swapAt(col, pivot)
            let d = M[col][col]
            for j in col..<(n + 1) { M[col][j] /= d }
            for r in 0..<n where r != col {
                let f = M[r][col]
                for j in col..<(n + 1) { M[r][j] -= f * M[col][j] }
            }
        }
        return (0..<n).map { M[$0][n] }
    }
}
