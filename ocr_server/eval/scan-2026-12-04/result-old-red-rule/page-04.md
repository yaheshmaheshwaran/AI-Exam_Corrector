DIAGRAM:

<mermaid>
graph TD
    subgraph Sensors
        A[Sensors]
    end

    subgraph Processors
        B[Processors]
    end

    subgraph Memory
        C[Memory]
    end

    subgraph Actuators
        D[Actuators]
    end

    A --> B
    B --> C
    C --> D
</mermaid>

WORKING:

i) Processors:
The processors contain the informations of the input data & the functions. It requires data from the sensors and provides the makes decision based on the information provided and it passed what work has to be completed to the actuators.

ii) Sensors:
Sensors are the input source. Sensors gets information from the surrounding or from required source and provides the information to the processor. This data is used by the processor.

<footer>4</footer>