import "../../buffers";
import "triangle";

[[vk::binding(0,2)]] StructuredBuffer<CameraData> CameraBuffer : register(t0, space2);

[[vk::binding(0,3)]]
cbuffer uniforms : register(b0, space3) {
	uint flatshading;
} uniforms;

struct FSOutput {
    float4 colour : SV_Target0;
    float depthValue : SV_Target1;
};

[shader("fragment")]
FSOutput main(FSInput input) {
	CameraData camera = CameraBuffer[0];
	float3 N = normalize(input.normal);
	if (uniforms.flatshading != 0) {
		N = normalize(-cross(ddx(input.worldPos), ddy(input.worldPos)));
		if (dot(N, input.normal) < 0.0) N = -N;
	}
	float3 V = normalize(camera.CameraPosition.xyz - input.worldPos);
	float3 L = normalize(camera.LightPosition.xyz - input.worldPos);
	float3 H = normalize(V + L);

	float roughness = 0.72;
	float metallic = 0.0;
	float alpha = roughness * roughness;
	float alpha2 = alpha * alpha;
	float nDotL = max(dot(N, L), 0.0);
	float nDotV = max(dot(N, V), 0.001);
	float nDotH = max(dot(N, H), 0.0);
	float vDotH = max(dot(V, H), 0.0);

	float denominator = nDotH * nDotH * (alpha2 - 1.0) + 1.0;
	float distribution = alpha2 / max(3.14159265 * denominator * denominator, 0.0001);
	float k = (roughness + 1.0) * (roughness + 1.0) / 8.0;
	float geometryV = nDotV / (nDotV * (1.0 - k) + k);
	float geometryL = nDotL / (nDotL * (1.0 - k) + k);
	float3 f0 = lerp(float3(0.04, 0.04, 0.04), input.colour.rgb, metallic);
	float3 fresnel = f0 + (1.0 - f0) * pow(1.0 - vDotH, 5.0);
	float3 specular = distribution * geometryV * geometryL * fresnel / max(4.0 * nDotV * nDotL, 0.001);
	float3 diffuse = (1.0 - fresnel) * (1.0 - metallic) * input.colour.rgb / 3.14159265;

	float3 direct = (diffuse + specular) * camera.LightColour.rgb * nDotL * 4.0;
	float3 ambient = input.colour.rgb * (0.08 + 0.12 * max(N.y, 0.0));
	float3 finalColour = ambient + direct;
    FSOutput output;
    output.colour = float4(finalColour, 1.0);
    output.depthValue = input.position.z;
    return output;
}
