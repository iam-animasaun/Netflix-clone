pipeline {
    agent { label 'jenkins-agent' }  

    options {
        timeout(time: 60, unit: 'MINUTES')
        disableConcurrentBuilds()
        buildDiscarder(logRotator(numToKeepStr: '10'))
    }

    environment {
        SCANNER_HOME       = tool 'sonar-scanner'
        SONAR_SCANNER_OPTS = '-Xmx512m'
        IMAGE_NAME         = 'netflix'
        REGISTRY           = '192.168.20.90:5000'
    }

    stages {
        stage('Checkout') {
            steps { checkout scm }
        }

        stage('SonarQube Analysis') {
            steps {
                withSonarQubeEnv('sonar-server') {
                    sh '''
                        ${SCANNER_HOME}/bin/sonar-scanner \
                          -Dsonar.projectKey=Netflix \
                          -Dsonar.projectName=Netflix \
                          -Dsonar.sources=src \
                          -Dsonar.javascript.node.maxspace=768
                    '''
                }
            }
        }

        stage('Quality Gate') {
            steps {
                timeout(time: 10, unit: 'MINUTES') {
                    waitForQualityGate abortPipeline: true
                }
            }
        }

        stage('Trivy FS Scan') {
            steps {
                sh 'trivy fs --skip-db-update --scanners vuln,secret --severity HIGH,CRITICAL --exit-code 0 -o trivy-fs.txt .'
            }
        }

        stage('Docker Build') {
            steps {
                withCredentials([string(credentialsId: 'tmdb-api-key', variable: 'TMDB_KEY')]) {
                    sh 'docker build --secret id=tmdb_key,env=TMDB_KEY -t ${IMAGE_NAME}:${BUILD_NUMBER} .'
                }
            }
        }

        stage('Trivy Image Scan') {
            steps {
                sh 'trivy image --skip-db-update --severity HIGH,CRITICAL --ignore-unfixed --exit-code 0 -o trivy-image.txt ${IMAGE_NAME}:${BUILD_NUMBER}'
            }
        }

        stage('Push to Registry') {
            steps {
                sh '''
                    docker tag ${IMAGE_NAME}:${BUILD_NUMBER} ${REGISTRY}/${IMAGE_NAME}:${BUILD_NUMBER}
                    docker push ${REGISTRY}/${IMAGE_NAME}:${BUILD_NUMBER}
                '''
            }
        }
    }

    post {
        always {
            archiveArtifacts artifacts: 'trivy-*.txt', allowEmptyArchive: true
            sh 'docker rmi ${IMAGE_NAME}:${BUILD_NUMBER} ${REGISTRY}/${IMAGE_NAME}:${BUILD_NUMBER} || true'
        }
    }
}
