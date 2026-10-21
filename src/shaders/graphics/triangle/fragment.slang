import "../../camera";
import "triangle";
import "../vfx";

[[vk::binding(0,2)]]
StructuredBuffer<CameraData> CameraBuffer : register(t0, space2);

[[vk::binding(0,3)]]
cbuffer uniforms : register(b0, space3) {
	uint flatshading;
} uniforms;

[shader("fragment")]
float4 main(FSInput input) : SV_Target0 {
    CameraData camera = CameraBuffer[0];

    float3 N = normalize(input.normal);
    if (uniforms.flatshading != 0) {
	    float3 faceN = normalize(-cross(ddx(input.worldPos), ddy(input.worldPos)));
	    N = clamp(N, 0.0, 0.1)*0.00001 + faceN;
    }
    float3 V = normalize(camera.CameraPosition.xyz - input.worldPos);
    float3 L = normalize(camera.LightPosition.xyz - input.worldPos);

    float3 ambientIntensity = 0.3 * abs(dot(N, normalize(input.worldPos)));
    float3 ambient = ambientIntensity * input.colour.rgb;

    float diffuseFactor = max(dot(N, L), 0.0);
    float diffuseFactorFloating = dot(N, L);
    if (diffuseFactorFloating < 0.0) diffuseFactorFloating /= -5.0;

    float3 diffuse = diffuseFactorFloating * input.colour.rgb * camera.LightColour.rgb;

    float3 specular = float3(0.0, 0.0, 0.0);
    if (diffuseFactor > 0.0) {
        float3 H = normalize(L + V);
        float shininess = 32.0 + 1280.0*pow(clamp(1.0-abs(input.colour.b), 0.0, 1.0), 3.0);
        float specularFactor = pow(max(dot(N, H), 0.0), shininess);

        float specularStrength = 0.5;
        specular = specularFactor * specularStrength * camera.LightColour.rgb;
    }

    float3 finalColour = ambient + diffuse + specular;

    // Ground / height fog
    //float3 clearColour = float3(0.5, 0.7, 0.9);
	//
	//float groundHeight = 0.0;
	//float fogDensity = 0.015;
	//float heightFalloff = 0.08;
	//
	//float cameraHeight = max(camera.CameraPosition.y - groundHeight, 0.0);
	//float fragmentHeight = max(input.worldPos.y - groundHeight, 0.0);
	//
	//float distanceToCamera = length(camera.CameraPosition.xyz - input.worldPos);

    // Average fog density along the camera-to-fragment ray.
    //float heightDelta = fragmentHeight - cameraHeight;
    //float averageHeightDensity;
    /*

    if (abs(heightDelta) > 0.001) {
        averageHeightDensity =
            (exp(-heightFalloff * cameraHeight) -
             exp(-heightFalloff * fragmentHeight)) /
            (heightFalloff * heightDelta);
    } else {
        averageHeightDensity = exp(-heightFalloff * cameraHeight);
    }

    float fogAmount = 1.0 - exp(
        -fogDensity * distanceToCamera * averageHeightDensity
    );
    fogAmount = saturate(fogAmount);

    finalColour = lerp(finalColour, clearColour, fogAmount);
    */


    return float4(linear_to_srgb(finalColour), lerp(input.colour.a, 1.0, 0.75));
}
