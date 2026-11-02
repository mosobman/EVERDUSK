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
		N = normalize(-cross(ddx(input.viewPos), ddy(input.viewPos)));
		if (dot(N, input.normal) < 0.0) N = -N;
	}
	float3 V = normalize(camera.CameraPosition.xyz - input.worldPos);
	float3 L1 = normalize(camera.LightPosition.xyz - input.worldPos);
	float3 L2 = -L1;
	float3 H1 = normalize(V + L1);
	float3 H2 = normalize(V + L2);

	float roughness = 0.72;
	float metallic = 0.0;
	float alpha = roughness * roughness;
	float alpha2 = alpha * alpha;
	float nDotL1 = max(dot(N, L1)*0.5 + 0.5, 0.0);
	float nDotL2 = max(dot(N, L2), 0.0);
	float nDotV  = max(dot(N,  V), 0.001);
	float nDotH1 = max(dot(N, H1), 0.0);
	float nDotH2 = max(dot(N, H2), 0.0);
	float vDotH1 = max(dot(V, H1), 0.0);
	float vDotH2 = max(dot(V, H2), 0.0);

	float denominator1 = nDotH1 * nDotH1 * (alpha2 - 1.0) + 1.0;
	float denominator2 = nDotH2 * nDotH2 * (alpha2 - 1.0) + 1.0;
	float distribution1 = alpha2 / max(3.14159265 * denominator1 * denominator1, 0.0001);
	float distribution2 = alpha2 / max(3.14159265 * denominator2 * denominator2, 0.0001);
	float k = (roughness + 1.0) * (roughness + 1.0) / 8.0;
	float geometryV = nDotV / (nDotV * (1.0 - k) + k);
	float geometryL1 = nDotL1 / (nDotL1 * (1.0 - k) + k);
	float geometryL2 = nDotL2 / (nDotL2 * (1.0 - k) + k);
	float3 f0 = lerp(float3(0.04, 0.04, 0.04), input.colour.rgb, metallic);
	float3 fresnel1 = f0 + (1.0 - f0) * pow(1.0 - vDotH1, 5.0);
	float3 fresnel2 = f0 + (1.0 - f0) * pow(1.0 - vDotH2, 5.0);
	float3 specular1 = distribution1 * geometryV * geometryL1 * fresnel1 / max(4.0 * nDotV * nDotL1, 0.001);
	float3 specular2 = distribution2 * geometryV * geometryL2 * fresnel2 / max(4.0 * nDotV * nDotL2, 0.001);
	float3 diffuse1 = (1.0 - fresnel1) * (1.0 - metallic) * input.colour.rgb / 3.14159265;
	float3 diffuse2 = (1.0 - fresnel2) * (1.0 - metallic) * input.colour.rgb / 3.14159265;

	float3 direct1 = (diffuse1 + specular1) * camera.LightColour.rgb * nDotL1 * 4.0;
	float3 direct2 = (diffuse2 + specular2) * lerp(camera.LightColour.rgb, camera.LightColour.bgr, 0.75) * nDotL2 * 4.0;
	float3 finalColour = direct1*2.0 + 0.75*direct2;
    FSOutput output;
    output.colour = float4(finalColour, 1.0);
    output.depthValue = input.position.z;
    return output;
}
