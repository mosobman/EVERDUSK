
struct VSInput {
    float3 position : TEXCOORD0;
    float3 normal   : TEXCOORD1;
    float4 colour   : TEXCOORD2;
};

struct VSOutput {
    float4 position : SV_Position;
    nointerpolation float3 normal   : TEXCOORD0;
    nointerpolation float4 colour   : TEXCOORD1;
    float3 worldPos : TEXCOORD2;
};

typedef VSOutput FSInput;
