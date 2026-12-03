# azure-platform

A small but complete Azure environment, written in Terraform: a hub-spoke network, a web tier spread over three availability zones, and private storage. It is designed to lose a zone and keep answering.

I built it as a study lab, to show how I design for Azure and how I write Terraform.

> **This is a reference lab, not a running environment.** The code is validated against the real `azurerm` 5.x schema and covered by automated tests, but I have not deployed it to Azure. The failure behaviour below is what the design is meant to do, not something I measured.

```mermaid
flowchart LR
  agw([azure-app-gateway lab<br/>HTTPS and WAF]) --> fw
  subgraph hub[Hub VNet 10.0.0.0/22]
    fw[Azure Firewall Basic<br/>zones 1-2-3]
  end
  subgraph spoke[Spoke VNet 10.1.0.0/22]
    lb[Internal Load Balancer<br/>zone-redundant]
    lb --> vm1[VM zone 1]
    lb --> vm2[VM zone 2]
    lb --> vm3[VM zone 3]
    pe[Private Endpoint]
  end
  fw -->|over peering| lb
  vm1 & vm2 & vm3 -->|managed identity| pe
  pe --> st[(Blob Storage ZRS)]
  vm1 & vm2 & vm3 -.->|default route| fw
  fw -.->|allowlist| net([Ubuntu mirrors])
```

## Where to look

| Topic | File |
| :-- | :-- |
| Hub-spoke, peering, forced routing, network security groups | [`terraform/network.tf`](terraform/network.tf) |
| Firewall with an outbound allowlist | [`terraform/firewall.tf`](terraform/firewall.tf) |
| Scale set across zones, health checks, rolling upgrades, repair, autoscale | [`terraform/compute.tf`](terraform/compute.tf) |
| Private Endpoint, private DNS, managed identity, least-privilege role | [`terraform/storage.tf`](terraform/storage.tf) |
| Firewall logs, health alert, budget alert | [`terraform/monitoring.tf`](terraform/monitoring.tf) |
| Architecture rules as tests, with a mocked provider | [`terraform/tests/architecture.tftest.hcl`](terraform/tests/architecture.tftest.hcl) |

## Design decisions

**The load balancer is internal.** The spoke's default route points to the firewall. With a public load balancer, replies would go to a firewall that never saw the request, and it would drop them. [Microsoft recommends](https://learn.microsoft.com/en-us/azure/firewall/integrate-lb) an internal load balancer instead.

**The lab has no public entry of its own.** The firewall could publish the app, but only by passing the connection along, with no TLS and no inspection of the requests. [azure-app-gateway](https://github.com/marciosaraujo/azure-app-gateway) does that job and adds the firewall and network security rules it needs.

**VMs install nothing at boot.** The app uses only the Python standard library, so a replacement VM does not depend on a package mirror.

**The health check ignores storage.** If it did not, a storage outage would mark every VM unhealthy and Azure would start replacing machines that work.

**Zone balance is best effort.** Strict balance would block scale-out while a zone is down, which is when it is needed.

**The workload has no stored secret.** VMs reach storage with a managed identity, and shared keys are disabled. Port 22 is closed.

## How it should behave when something fails

| Failure | Expected response |
| :-- | :-- |
| The app stops on one VM | The probe removes it after two failed checks, 5 s apart. Automatic repair replaces the VM once the 10-minute grace period has passed |
| A whole zone goes down | The other two zones keep serving. Firewall, load balancer IP and storage are zone-redundant |
| CPU stays above 70% | Autoscale adds VMs, up to five |
| Region goes down | **Not covered.** This is a single-region design |

## Tests

Terraform 1.17 and Python 3 are enough:

```bash
python3 app/test_app.py
cd terraform && terraform init -backend=false && terraform test
```

The Terraform tests use a mocked provider, so they need no Azure account. They fail if a change breaks the design: three zones, no public IPs on VMs, default route through the firewall, private storage, no public entry. The same checks run in GitHub Actions on every pull request.

They cannot prove what only Azure can answer, such as quotas, regional capacity and real failover time.

## Cost

It would cost about **US$ 0.47 per hour** in East US 2 (retail prices read on 2026-12-03), or roughly US$ 340 if left on for a month. Disks, traffic and logs are extra.

| Resource | US$/hour |
| :-- | --: |
| Azure Firewall Basic | 0.395 |
| 3 × Standard_B2ats_v2 | 0.028 |
| Standard Load Balancer | 0.025 |
| 2 public IPs | 0.010 |
| Private Endpoint | 0.010 |

The firewall is most of the bill, so this fits a deploy, test and destroy cycle. The budget alert sends an email but does not stop anything.

## Deploy it yourself

Optional, and it creates billed resources. You need Terraform 1.17, the Azure CLI, and the Owner role on the subscription (the code creates a role assignment).

Create the state storage once:

```bash
az login
export ARM_SUBSCRIPTION_ID=$(az account show --query id -o tsv)
az group create -n rg-tfstate -l eastus2
az storage account create -n <your-state-account> -g rg-tfstate -l eastus2 --sku Standard_ZRS --allow-shared-key-access false --allow-blob-public-access false
az role assignment create --role "Storage Blob Data Contributor" --assignee $(az ad signed-in-user show --query id -o tsv) --scope $(az storage account show -n <your-state-account> -g rg-tfstate --query id -o tsv)
az storage container create -n tfstate --account-name <your-state-account> --auth-mode login
```

Check that your subscription can use the VM size in all three zones:

```bash
az vm list-skus -l eastus2 --size Standard_B2ats_v2 --zone -o table
```

Then, from `terraform/`:

```bash
cp backend.hcl.example backend.hcl             # fill in
cp terraform.tfvars.example terraform.tfvars   # fill in
terraform init -backend-config=backend.hcl
terraform plan -out=lab.tfplan
terraform apply lab.tfplan
```

### Check the result

The app is reachable once [azure-app-gateway](https://github.com/marciosaraujo/azure-app-gateway) is deployed. Use the host name you chose there:

```bash
curl https://vm.lab.example.com/                       # which VM and zone answered
curl https://vm.lab.example.com/storage                # storage_ip must be a 10.1.1.x address
../scripts/failover.sh https://vm.lab.example.com 1    # power off zone 1 and count failures
```

Outbound traffic the firewall blocked, in Log Analytics:

```kusto
AZFWApplicationRule | where Action == "Deny" | summarize count() by Fqdn
```

### Destroy

```bash
terraform destroy
```

## Known limits

- The VMs speak HTTP inside the private network. TLS ends at the Application Gateway.
- One resource group, to keep the lab easy to destroy. A company would split hub and spokes into separate subscriptions.

## Related labs

Each one has its own repository and state, finds the hub by name and adds its own rule group to the firewall policy.

- [azure-app-gateway](https://github.com/marciosaraujo/azure-app-gateway): the HTTPS entry, with a web application firewall, for this lab and the cluster.
- [aks-gitops](https://github.com/marciosaraujo/aks-gitops): a private AKS cluster as another spoke of this hub.
