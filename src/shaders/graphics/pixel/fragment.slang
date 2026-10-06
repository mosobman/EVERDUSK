[[vk::binding(0,2)]]
Sampler2D<float4> source : register(t0, space2);

struct PSInput {
    float4 position : SV_Position;
    float2 uv       : TEXCOORD0;
};

[shader("fragment")]
float4 main(PSInput input) : SV_Target0 {
    return source.Sample(input.uv);
}
