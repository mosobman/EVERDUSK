[[vk::binding(0,2)]] Sampler2D<float4>            InputColor   : register(t0, space2);
[[vk::binding(1,2)]] Sampler2D<float>             InputDepth   : register(t1, space2);
[[vk::binding(2,2)]] StructuredBuffer<CameraData> CameraBuffer : register(t2, space2);
[[vk::binding(3,2)]] StructuredBuffer<PlanetData> PlanetBuffer : register(t3, space2);

import "../../buffers";
import "../../vfx/io";

static const float ATMOSPHERE_HEIGHT = 500000.0;

struct FSOutput {
	float4 colour     : SV_Target0;
	float  depthValue : SV_Target1;
	float  depth      : SV_Depth;
};

float3 view_ray(float2 uv, CameraData camera) {
	float2 ndc = float2(uv.x * 2.0 - 1.0, 1.0 - uv.y * 2.0);
	return normalize(
		camera.CameraForward.xyz +
		camera.CameraRight.xyz   * ndc.x * camera.ViewParams.x * camera.ViewParams.y +
		camera.CameraUp.xyz      * ndc.y * camera.ViewParams.x
	);
}

bool sphere_hit(float3 origin, float3 direction, float3 center, float radius, out float hit) {
	float3 offset = origin - center;
	float b = dot(offset, direction);
	float c = dot(offset, offset) - radius * radius;
	float discriminant = b * b - c;
	if (discriminant < 0.0) {
		hit = 0.0;
		return false;
	}
	float root = sqrt(discriminant);
	float nearHit = -b - root;
	float farHit = -b + root;
	hit = nearHit > 0.0 ? nearHit : farHit;
	return hit > 0.0;
}

// Returns the near and far intersections of a sphere.
bool sphere_interval(
	float3 origin,
	float3 direction,
	float3 center,
	float radius,
	out float nearHit,
	out float farHit
) {
	float3 offset = origin - center;
	float b = dot(offset, direction);
	float c = dot(offset, offset) - radius * radius;
	float discriminant = b * b - c;

	if (discriminant < 0.0) {
		nearHit = 0.0;
		farHit = 0.0;
		return false;
	}

	float root = sqrt(discriminant);
	nearHit = -b - root;
	farHit = -b + root;

	return farHit > 0.0;
}

// Calculates the ray distance through the atmospheric shell,
// stopping at maxDistance and excluding the planet interior.
float atmosphere_distance(
	float3 origin,
	float3 direction,
	float3 center,
	float planetRadius,
	float maxDistance
) {
	float outerNear, outerFar;

	if (!sphere_interval(
		origin, direction, center,
		planetRadius + ATMOSPHERE_HEIGHT*1.5,
		outerNear, outerFar
	)) {
		return 0.0;
	}

	float start = max(outerNear, 0.0);
	float end = min(outerFar, maxDistance);

	if (end <= start) return 0.0;

	float distance = end - start;

	// Remove the section of the ray inside the planet.
	float innerNear, innerFar;

	if (sphere_interval(
		origin, direction, center,
		planetRadius,
		innerNear, innerFar
	)) {
		float innerStart = max(innerNear, start);
		float innerEnd = min(innerFar, end);

		distance -= max(innerEnd - innerStart, 0.0);
	}

	return max(distance, 0.0);
}

float3 get_star_field(float3 rayDir) {
    float noise1 = frac(sin(dot(floor(rayDir * +300.0), float3(12.9898, 78.233, 45.164).xyz)) * 43758.5453);
    float noiseR = frac(sin(dot(floor(rayDir * -300.0), float3(12.9898, 78.233, 45.164).xyz)) * 43758.5453);
    float noiseG = frac(sin(dot(floor(rayDir * +300.0), float3(12.9898, 78.233, 45.164).zxy)) * 43758.5453);
    float noiseB = frac(sin(dot(floor(rayDir * -300.0), float3(12.9898, 78.233, 45.164).zxy)) * 43758.5453);
    float starIntensity = smoothstep(0.996, 1.0, noise1);
    return float3(noiseR, noiseG, noiseB) * starIntensity * 2.0;
}

float get_sun_disk(float3 rayDir, float3 lightDir) {
    float cosAngle = max(0.0, dot(rayDir, lightDir));
    float sunDisk = smoothstep(0.9992, 0.9998, cosAngle); 
    float sunGlow = pow(cosAngle, 1000.0) * 0.2;
    return (sunDisk + sunGlow) * 4.0;
}

[shader("fragment")]
FSOutput main(FSInput input) {
	CameraData camera = CameraBuffer[0];
	float4 scene = InputColor.Sample(input.uv);
	float sceneDepth = InputDepth.SampleLevel(input.uv, 0.0);
    float3 lightDir = normalize(camera.LightPosition.xyz - camera.CameraPosition.xyz);
	float3 ray = view_ray(input.uv, camera);

	float nearestHit = 3.402823e+38;
	uint hitPlanet = 0;
	bool found = false;

	for (uint i = 0; i < camera.PlanetCount; ++i) {
		PlanetData planet = PlanetBuffer[i];
		float hit;
		float oceanRadius = planet.positionRadius.w;

		if (sphere_hit(camera.CameraPosition.xyz, ray, planet.positionRadius.xyz, oceanRadius, hit)) {
			if (hit < nearestHit) {
				nearestHit = hit;
				hitPlanet = i;
				found = true;
			}
		}
	}

	if (sceneDepth <= 0.0) {
        float3 backgroundSky = get_star_field(ray);
        backgroundSky += camera.LightColour.rgb * get_sun_disk(ray, lightDir);
        backgroundSky += lerp(camera.LightColour.rgb, float3(0.1,0.3,0.5), 0.75) * 0.5 * get_sun_disk(ray, -lightDir);
        scene.rgb += backgroundSky;
    }

	FSOutput output;
	output.colour = scene;
	output.depthValue = sceneDepth;
	output.depth = sceneDepth;

	float3 finalColour = scene.rgb;
	float sceneDistance = 3.402823e+38;
	float forward_cos = dot(ray, camera.CameraForward.xyz);

	if (sceneDepth > 0.0 && forward_cos > 1e-6) {
		sceneDistance = camera.ViewParams.z / (sceneDepth * forward_cos);
	}

	float3 deepColor  = float3(0.008, 0.075, 0.12); 
	float3 shoreColor = float3(0.025, 0.28, 0.32);  
	float depthMultiplier = 0.0005;

	bool cameraSubmerged = false;
	bool oceanVisible = false;

	// ------------------------------------------------------------
	// Ocean
	// ------------------------------------------------------------

	if (found && nearestHit < sceneDistance - 0.5) {
		PlanetData planet = PlanetBuffer[hitPlanet];

		float3 hitPosition = camera.CameraPosition.xyz + ray * nearestHit;
		float4 clip = mul(camera.ViewProjectionMatrix, float4(hitPosition, 1.0));

		if (clip.w > 0.0) {
			float oceanDepth = clamp(clip.z / clip.w, 0.0, 1.0);

			float waterDepth = sceneDistance - nearestHit;
			float depthAlpha = saturate(1.0 - exp(-waterDepth * depthMultiplier));
			float3 oceanColour = lerp(shoreColor, deepColor, depthAlpha);

			float3 surfaceNormal = normalize(hitPosition - planet.positionRadius.xyz);
			float3 lightDirection = normalize(camera.LightPosition.xyz - hitPosition);
			float3 viewDirection = -ray;
			float3 halfDirection1 = normalize(+lightDirection + viewDirection);
			float3 halfDirection2 = normalize(-lightDirection + viewDirection);
			float NdotL1 = saturate(dot(surfaceNormal, +lightDirection));
			float NdotL2 = saturate(dot(surfaceNormal, -lightDirection));

			oceanColour = oceanColour*NdotL1 + oceanColour*NdotL2;

			float specularExponent = 128.0;
			float specularIntensity = 1.2;
			float specular1 = pow(max(dot(surfaceNormal, halfDirection1), 0.0), specularExponent);
			float specular2 = pow(max(dot(surfaceNormal, halfDirection2), 0.0), specularExponent);

			oceanColour += float3(1.0, 0.93, 0.85) * camera.LightColour.rgb * specular1 * specularIntensity * NdotL1;
			oceanColour += float3(1.0, 0.93, 0.85) * lerp(camera.LightColour.rgb, camera.LightColour.bgr, 0.75) * specular2 * specularIntensity * NdotL2;

			finalColour = lerp(scene.rgb, oceanColour, depthAlpha);

			output.depthValue = oceanDepth;
			output.depth = oceanDepth;

			oceanVisible = true;
		}
	}

	// ------------------------------------------------------------
	// Atmosphere
	// ------------------------------------------------------------

	// Stop at the nearest visible surface.
	// For ocean pixels, use the analytically calculated ocean distance.
	float atmosphereLimit = oceanVisible ? nearestHit : sceneDistance;

	float atmosphereDistance = 0.0;

	for (uint i = 0; i < camera.PlanetCount; ++i) {
		PlanetData planet = PlanetBuffer[i];

		atmosphereDistance += atmosphere_distance(
			camera.CameraPosition.xyz,
			ray,
			planet.positionRadius.xyz,
			planet.positionRadius.w,
			atmosphereLimit
		);
	}

	// Beer-Lambert exponential fog: T = e^(-d).
	float transmittance = exp(-atmosphereDistance / ATMOSPHERE_HEIGHT);
	float fogAmount = 1.0 - transmittance;

	float3 atmosphereColour = float3(0.1, 0.3, 0.5);

	finalColour = lerp(finalColour, atmosphereColour, fogAmount);

	output.colour = float4(finalColour, 1.0);

	return output;
}
