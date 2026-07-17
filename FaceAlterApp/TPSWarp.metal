#include <metal_stdlib>
using namespace metal;

kernel void tps_warp_kernel(
    texture2d<float, access::sample> refTexture [[texture(0)]],
    texture2d<float, access::write> outTexture [[texture(1)]],
    device const float2* controlPoints [[buffer(0)]],
    device const float2* coefficients [[buffer(1)]],
    constant int& numControlPoints [[buffer(2)]],
    uint2 gid [[thread_position_in_grid]]
) {
    if (gid.x >= outTexture.get_width() || gid.y >= outTexture.get_height()) {
        return;
    }

    float2 p = float2(gid.x, gid.y);
    float2 sum = float2(0.0);
    
    for (int i = 0; i < numControlPoints; i++) {
        float r = distance(p, controlPoints[i]);
        float u_val = 0.0;
        if (r > 0.0) {
            u_val = r * r * log(r);
        }
        sum += coefficients[i] * u_val;
    }
    
    float2 a1 = coefficients[numControlPoints];
    float2 a2 = coefficients[numControlPoints + 1];
    float2 a3 = coefficients[numControlPoints + 2];
    
    float2 srcPoint = sum + a1 + a2 * p.x + a3 * p.y;
    
    float2 refSize = float2(refTexture.get_width(), refTexture.get_height());
    float2 sampledCoord = float2(srcPoint.x, refSize.y - srcPoint.y) / refSize;
    
    constexpr sampler s(filter::linear, address::clamp_to_zero);
    float4 color = refTexture.sample(s, sampledCoord);
    
    outTexture.write(color, gid);
}
