[[vk::binding(0,2)]]
Sampler2D<float4> SceneColor : register(t0, space2);
[[vk::binding(1,2)]]
Sampler2D<float4> PreviousExposure : register(t1, space2);

[[vk::binding(0,3)]]
cbuffer ExposureParams : register(b0, space3) {
    float Adaptation;
    uint Initialized;
};

struct FSInput {
    float4 position : SV_Position;
    float2 uv : TEXCOORD0;
};

[shader("fragment")]
float4 main(FSInput input) : SV_Target0 {
    uint width, height, levels;
    SceneColor.GetDimensions(0, width, height, levels);
    float averageLogLuminance = SceneColor.SampleLevel(input.uv, float(levels - 1)).a;
    float targetExposure = clamp(0.18 / max(exp(averageLogLuminance), 0.0001), 0.25, 8.0);
    float exposure = targetExposure;
    if (Initialized != 0) {
        float previous = PreviousExposure.SampleLevel(float2(0.5, 0.5), 0.0).r;
        exposure = lerp(previous, targetExposure, saturate(Adaptation));
    }
    return float4(exposure, exposure, exposure, 1.0);
}
