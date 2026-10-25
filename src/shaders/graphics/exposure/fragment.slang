[[vk::binding(0,2)]]
Sampler2D<float4> SceneColor : register(t0, space2);
[[vk::binding(1,2)]]
Sampler2D<float4> ExposureTexture : register(t1, space2);
[[vk::binding(2,2)]]
Sampler2D<float> SceneDepth : register(t2, space2);

struct FSInput {
    float4 position : SV_Position;
    float2 uv : TEXCOORD0;
};

struct FSOutput {
    float4 colour : SV_Target0;
    float depthValue : SV_Target1;
    float depth : SV_Depth;
};

[shader("fragment")]
FSOutput main(FSInput input) {
    float4 scene = SceneColor.Sample(input.uv);
    float exposure = ExposureTexture.SampleLevel(float2(0.5, 0.5), 0.0).r;
    FSOutput output;
    float depth = SceneDepth.SampleLevel(input.uv, 0.0);
    output.colour = float4(scene.rgb * exposure, scene.a);
    output.depthValue = depth;
    output.depth = depth;
    return output;
}
