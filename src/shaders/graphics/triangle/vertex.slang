
import "../../camera";
import "triangle";

[[vk::binding(0,0)]]
StructuredBuffer<CameraData> CameraBuffer : register(t0, space0);

[shader("vertex")]
VSOutput main(VSInput input) {
	CameraData camera = CameraBuffer[0];
    VSOutput output;
    output.position = mul(camera.ModelViewProjectionMatrix, float4(input.position, 1.0));
    output.normal = mul((float3x3)camera.ModelMatrix, input.normal);
    output.colour = input.colour;
    output.worldPos = mul((float3x3)camera.ModelMatrix, input.position);
    return output;
}
