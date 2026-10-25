[[vk::binding(0,2)]]
Sampler2D<float4> InputColor : register(t0, space2);

struct FSInput { float4 position : SV_Position; float2 uv : TEXCOORD0; };

[shader("fragment")]
float4 main(FSInput input) : SV_Target0 {
    float3 color = max(InputColor.Sample(input.uv).rgb, 0.0);
    color = (color * (2.51 * color + 0.03)) /
        (color * (2.43 * color + 0.59) + 0.14);
    color = saturate(color);
    float3 encoded = lerp(
        12.92 * color,
        1.055 * pow(color, 1.0 / 2.4) - 0.055,
        step(0.0031308, color)
    );
    return float4(encoded, 1.0);
}
