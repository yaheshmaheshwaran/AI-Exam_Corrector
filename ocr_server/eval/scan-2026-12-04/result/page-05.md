iii) Actuators:
Actuators completes the physical actions that it has to complete which was instructed by the processor.

iv) Memory:
All the required data such as program & information provided to processor, Data read by the sensor are stored in the memory.

<u>WORKFLOW:</u>
<mermaid>
graph TD
    A[Processors] --> B[Sensors]
    B --> C[Data]
    C --> D[Processor]
    D --> E[Actuator]
    E --> F[Physical Action]
</mermaid>

<u>CONCLUSION:</u>
Hence in smart greenhouse systems, the DHT22 sensors checks the temperature & humidity levels and it sends the data to processors, then the processor decides what to do and sends it to the actuators and it does physical action.

Page No. 5