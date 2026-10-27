
import "../../buffers";
import "triangle";
import "../../vfx/linear";

[[vk::binding(0,0)]] StructuredBuffer<CameraData> CameraBuffer : register(t0, space0);

[shader("vertex")]
VSOutput main(VSInput input) {
	CameraData camera = CameraBuffer[0];
    VSOutput output;
    float4 worldPosition = mul(camera.ModelMatrix, float4(input.position, 1.0));
    output.position = mul(camera.ViewProjectionMatrix, worldPosition);
    output.normal = normalize(mul((float3x3)camera.ModelMatrix, input.normal));
    output.colour = float4(srgb_to_linear(input.colour.rgb), input.colour.a);
    output.worldPos = worldPosition.xyz;
    output.viewPos = output.worldPos-camera.CameraPosition.xyz;
    return output;
}
