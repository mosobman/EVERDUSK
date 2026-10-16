
[[vk::binding(0,1)]]
RWStructuredBuffer<float> buffer : register(u0, space1);

[shader("compute")]
[numthreads(1, 1, 1)]
void main(uint3 threadId : SV_DispatchThreadID)
{
    uint index = threadId.x;
    buffer[index] = buffer[index] + 1;
}
