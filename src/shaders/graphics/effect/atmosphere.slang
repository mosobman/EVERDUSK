
module atmosphere;

public namespace atmo
{

static const float AERIAL_SCALE  = 3.0;  // Higher value = more aerial perspective. A value of 1 is tuned to match reference implementation.
static const float NIGHT_LIGHT   = 2e-3; // Optional, cheap (free) non-physical night lighting. Makes twilight a bit purple which can look nice.
static const float SUN_DISC_SIZE = 1.0;  // 1 is physical sun size (0.5 degrees).

// Math
static const float INFINITY = 3.402823466e38;
static const float PI       = 3.14159265359;

// Atmosphere parameters (physical)
static const float3 C_RAYLEIGH        = (float3(5.802, 13.558, 33.100) * 1e-6);
static const float3 C_MIE             = (float3(3.996, 3.996, 3.996) * 1e-6);
static const float3 C_OZONE           = (float3(0.650, 1.881, 0.085) * 1e-6);

// Atmosphere parameters (approximation)
static const float RAYLEIGH_MAX_LUM = 2.5;
static const float MIE_MAX_LUM      = 0.5;

// Magic numbers
static const float M_EXPOSURE_MUL        = 0.23; // Tuned to match physical reference.
static const float M_FAKE_MS             = 0.3;  // Physical multiple scattering results in ~30% increase in energy.
static const float M_AERIAL              = 2.5;
static const float M_TRANSMITTANCE       = 0.25;
static const float M_LIGHT_TRANSMITTANCE = 1e6;
static const float M_MIN_LIGHT_ELEVATION = -0.3;
static const float M_DENSITY_HEIGHT_MOD  = 1e-12;
static const float M_DENSITY_CAM_MOD     = 10.0;
static const float M_OZONE               = 1.5;
static const float M_OZONE2              = 5.0;
static const float3 M_MIE                = float3(0.95, 0.85, 0.75);

float sq(float x) { return x*x; }
float pow4(float x) { return sq(x)*sq(x); }
float pow8(float x) { return pow4(x)*pow4(x); }
float saturate(float x) { return clamp(x, 0., 1.); }

// https://iquilezles.org/articles/intersectors/
float2 SphereIntersection(float3 rayStart, float3 rayDir, float3 sphereCenter, float sphereRadius)
{
	float3 oc = rayStart - sphereCenter;
    float b = dot(oc, rayDir);
    float c = dot(oc, oc) - sq(sphereRadius);
    float h = sq(b) - c;
    if (h < 0.0)
    {
        return float2(-1.0, -1.0);
    }
    else
    {
        h = sqrt(h);
        return float2(-b-h, -b+h);
    }
}
float2 PlanetIntersection(float3 rayStart, float3 rayDir, float3 planetCenter, float planetRadius)
{
	return SphereIntersection(rayStart, rayDir, planetCenter, planetRadius);
}
float2 AtmosphereIntersection(float3 rayStart, float3 rayDir, float3 planetCenter, float planetRadius, float atmoHeight)
{
	return SphereIntersection(rayStart, rayDir, planetCenter, planetRadius + atmoHeight);
}

float PhaseR(float costh)
{
	return (1.0+sq(costh))*0.06;
}
float PhaseM(float costh, float g)
{
	g = min(g, 0.9381);
	float k = 1.55*g-0.55*sq(g)*g;
	float a = 1.0-sq(k);
	float b = 12.57*sq(1.0-k*costh);
	return a/b;
}

float3 GetLightTransmittance(float3 position, float3 lightDir, float multiplier, float ozoneMultiplier, float atmoDensity)
{
    float lightExtinctionAmount = exp(-(saturate(lightDir.y + 0.05) * 40.0)) +
        exp(-(saturate(lightDir.y + 0.5) * 5.0)) * 0.4 +
        sq(saturate(1.0-lightDir.y)) * 0.02 +
        0.002;
	return exp(-(C_RAYLEIGH + C_MIE + C_OZONE * ozoneMultiplier) * lightExtinctionAmount * atmoDensity * multiplier * M_LIGHT_TRANSMITTANCE);
}
float3 GetLightTransmittance(float3 position, float3 lightDir, float atmoDensity)
{
	return GetLightTransmittance(position, lightDir, 1.0, 1.0, atmoDensity);
}

void GetRayleighMie(float opticalDepth, float densityR, float densityM, out float3 R, out float3 M)
{
    // Approximate marched Rayleigh + Mie scattering with some exp magic.
    R = (1.0 - exp(-opticalDepth * densityR * C_RAYLEIGH / RAYLEIGH_MAX_LUM)) * RAYLEIGH_MAX_LUM;
	M = (1.0 - exp(-opticalDepth * densityM * C_MIE / MIE_MAX_LUM)) * MIE_MAX_LUM;
}

// Main atmosphere function
public float3 GetAtmosphere(
    float3 rayStart,      // Camera position
    float3 rayDir,        // View direction
    float  rayLength,     // View distance
    float3 lightDir,      // Light (sun) direction
	float3 lightColor,    // Light (sun) color. Usually white
out float4 transmittance, // Atmospheric transmittance in xyz, planet intersection flag in w
    float4 fogFactor,     // (Optional) Fog "fade" factor. Can be used to add your own height fog or to fade the world out
    float  occlusion,      // (Optional) Scattering occlusion (god rays)
    float atmoHeight,
    float atmoDensity,
    float planetRadius,
    float3 planetCenter
) {
	// Planet and atmosphere intersection to get optical depth
	// TODO: Could simplify to circle intersection test if flat horizon is acceptable
	float2 t1 = PlanetIntersection(rayStart, rayDir, planetCenter, planetRadius);
	float2 t2 = AtmosphereIntersection(rayStart, rayDir, planetCenter, planetRadius, atmoHeight);
    
    float altitude = (length(rayStart - planetCenter) - planetRadius);
    float normAltitude = saturate(altitude / atmoHeight);

	if (t2.y < 0.0)
	{
		// Outside of atmosphere looking into space, return nothing
		transmittance = float4(1, 1, 1, 1);
		return float3(0, 0, 0);
	}
    else
    {
    /*
        t2.y -= max(0.0, t2.x);
//       float opticalDepth = t1.x > 0.0 ? min(t1.x, t2.y) : t2.y;
//#else
        float opticalDepth = t2.y;
//#endif

        // Optical depth modulators
        opticalDepth = min(rayLength, opticalDepth);
        opticalDepth = min(opticalDepth * M_AERIAL * AERIAL_SCALE, t2.y);
        */
        float segmentStart = max(t2.x, 0.0);
        float segmentEnd = min(t2.y, rayLength);
        
        // Stop at the planet surface if the ray intersects it.
        if (t1.x > segmentStart) {
            segmentEnd = min(segmentEnd, t1.x);
        }
        
        transmittance = float4(1.0, 1.0, 1.0, step(t1.x, 0.0));
        
        if (segmentEnd <= segmentStart) {
            return float3(0.0, 0.0, 0.0);
        }
        
        float segmentLength = segmentEnd - segmentStart;
        
        float shellLength = max(
            t2.y - max(t2.x, 0.0),
            0.0
        );
        
        float opticalDepth = min(
            segmentLength * M_AERIAL * AERIAL_SCALE,
            shellLength
        );
        
        // Sample the atmosphere along the actual visible ray segment.
        float sampleDistance = segmentStart + segmentLength * 0.5;
        float3 samplePosition = rayStart + rayDir * sampleDistance;
        
        float altitude =
            length(samplePosition - planetCenter) - planetRadius;
        
        float normAltitude = saturate(altitude / atmoHeight);

        // Altitude-based density modulators
        float hbias = 1.0-1.0/(2.0+sq(t2.y)*M_DENSITY_HEIGHT_MOD);
        hbias = pow(hbias, 1.0+normAltitude*M_DENSITY_CAM_MOD); // Really need a pow here, bleh
        float sqhbias = sq(hbias);
        float densityR = sqhbias * atmoDensity;
        float densityM = sq(sqhbias)*hbias * atmoDensity;

        // Apply light transmittance (makes sky red as sun approaches horizon)
        float ly = lightDir.y;
        ly += saturate(-lightDir.y + 0.02) * saturate(lightDir.y + 0.7);
        ly = clamp(ly, -1.0, 1.0);
        lightColor *= GetLightTransmittance(rayStart, float3(lightDir.x, ly, lightDir.z), hbias, M_OZONE2, atmoDensity);

//#ifndef LIGHT_COLOR_IS_RADIANCE
        // If used in an environment where light "color" is not defined in radiometric units
        // we need to multiply with PI to correct the output.
        lightColor *= PI;
//#endif

        float3 R, M;
        GetRayleighMie(opticalDepth, densityR, densityM, R, M);
        
        float3 E = (C_RAYLEIGH * densityR + C_MIE * densityM + C_OZONE * densityR * M_OZONE) * pow4(1.0 - normAltitude) * M_TRANSMITTANCE;

        float costh = dot(rayDir, lightDir);
        float phaseR = PhaseR(costh);
        float phaseM = PhaseM(costh, 0.88);
        
//#ifdef NIGHT_LIGHT
//        float nightLight = NIGHT_LIGHT;
//#else
        float nightLight = 0.0;
//#endif
        
        // Combined scattering
        float3 rayleigh = (phaseR * occlusion + phaseR * M_FAKE_MS) * lightColor + nightLight * phaseR;
        float3 mie = ((phaseM * occlusion + phaseR * M_FAKE_MS) * lightColor + nightLight * phaseR) * M_MIE;
        float3 scattering = mie * M + rayleigh * R;

        // View extinction, matched to reference
        transmittance.xyz = exp(-(opticalDepth + pow8(opticalDepth * 4.5e-6)) * E);
        // Store planet intersection flag in transmittance.w, useful for occluding clouds, celestial bodies etc.
        transmittance.w = step(t1.x, 0.0);

        if (fogFactor.w > 0.0)
        {
            // 2nd sample (all the way to atmosphere exit), used for fog fade.
            opticalDepth = t2.y;
            GetRayleighMie(opticalDepth, densityR, densityM, R, M);
            float3 scattering2 = mie * M + rayleigh * R;
            float3 transmittance2 = exp(-opticalDepth * E);

            scattering2 *= lerp(fogFactor.xyz, float3(1, 1, 1), sq(fogFactor.w)); // Fog color test
            scattering = lerp(scattering, scattering2, fogFactor.w);
            transmittance.xyz = lerp(transmittance.xyz, transmittance2, fogFactor.w);
        }

        return scattering * M_EXPOSURE_MUL;
    }
}

float3 GetSunDisc(float3 rayDir, float3 lightDir)
{
    const float A = cos(0.00436 * SUN_DISC_SIZE);
	float costh = dot(rayDir, lightDir);
	float disc = sqrt(smoothstep(A, 1.0, costh));
	return float3(disc, disc, disc);
}


}
